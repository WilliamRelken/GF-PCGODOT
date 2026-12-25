// PCGODOT native acceleration: the Expression node, a column at a time.
// Licensed under the Apache License, Version 2.0.
//
// Godot's Expression class runs once per point on Variants. This file reads
// the same text into the same operator tree and computes it on whole columns
// of plain numbers, for the part of the language whose result type is known
// before any point is looked at:
//
//   values      bool, int, float and Vector3: literals, true / false, PI, TAU,
//               Index, Size, arguments and streams of those types
//   operators   - not ! * / % + - < <= > >= == != and && or ||
//   members     .x .y .z of a Vector3
//   calls       Vector3(x, y, z) and the math functions in FUNCTIONS below
//
// Everything follows the engine: tokens and operator grouping are those of
// core/math/expression.cpp, arithmetic is what core/variant/variant_op.cpp
// does for each pair of types (int stays a wrapping 64-bit int, float is a
// double, a Vector3 works in 32-bit floats), number literals are read by
// String.to_int() / to_float(), and math functions are the engine's own
// utility functions, called through the extension interface.
//
// Anything else gives up: text outside the subset, an operand pair the engine
// rejects, a division or modulo by zero. The node then runs Expression, which
// computes the result or reports the error in its own words.

#include "loom_kernels.h"

#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <algorithm>
#include <cstdint>
#include <limits>
#include <vector>

using namespace godot;

namespace {

enum Kind {
	KIND_BOOL,
	KIND_INT,
	KIND_FLOAT,
	KIND_VECTOR,
};

// The values of one sub-expression: a single value that holds for every
// point, or one value per point, in the vector of its kind.
struct Column {
	Kind kind = KIND_INT;
	std::vector<uint8_t> bools;
	std::vector<int64_t> ints;
	std::vector<double> floats;
	std::vector<Vector3> vectors;

	static Column of_bool(bool p_value) {
		Column column;
		column.kind = KIND_BOOL;
		column.bools.push_back(p_value ? 1 : 0);
		return column;
	}
	static Column of_int(int64_t p_value) {
		Column column;
		column.kind = KIND_INT;
		column.ints.push_back(p_value);
		return column;
	}
	static Column of_float(double p_value) {
		Column column;
		column.kind = KIND_FLOAT;
		column.floats.push_back(p_value);
		return column;
	}
	static Column of_vector(const Vector3 &p_value) {
		Column column;
		column.kind = KIND_VECTOR;
		column.vectors.push_back(p_value);
		return column;
	}
	bool is_number() const { return kind == KIND_INT || kind == KIND_FLOAT; }
};

// r[k] = f(a[k], b[k]); a vector of one element stands for every point.
template <typename A, typename B, typename R, typename F>
void zip(const std::vector<A> &p_a, const std::vector<B> &p_b, std::vector<R> &r_out, F p_function) {
	const size_t count = std::max(p_a.size(), p_b.size());
	const size_t step_a = p_a.size() > 1 ? 1 : 0;
	const size_t step_b = p_b.size() > 1 ? 1 : 0;
	r_out.resize(count);
	for (size_t k = 0; k < count; k++) {
		r_out[k] = p_function(p_a[k * step_a], p_b[k * step_b]);
	}
}

template <typename A, typename R, typename F>
void map(const std::vector<A> &p_a, std::vector<R> &r_out, F p_function) {
	r_out.resize(p_a.size());
	for (size_t k = 0; k < p_a.size(); k++) {
		r_out[k] = p_function(p_a[k]);
	}
}

// The column as doubles: an int becomes the double a Variant makes of it.
const std::vector<double> &floats_of(const Column &p_column, std::vector<double> &r_scratch) {
	if (p_column.kind == KIND_FLOAT) {
		return p_column.floats;
	}
	map(p_column.ints, r_scratch, [](int64_t p_value) { return (double)p_value; });
	return r_scratch;
}

// The column as the 32-bit scalars a Vector3 is multiplied or divided by.
std::vector<real_t> scalars_of(const Column &p_column) {
	std::vector<real_t> scalars;
	if (p_column.kind == KIND_FLOAT) {
		map(p_column.floats, scalars, [](double p_value) { return (real_t)p_value; });
	} else {
		map(p_column.ints, scalars, [](int64_t p_value) { return (real_t)p_value; });
	}
	return scalars;
}

// What `and`, `or` and `not` make of a bool, an int or a float.
std::vector<uint8_t> truth_of(const Column &p_column) {
	std::vector<uint8_t> truth;
	switch (p_column.kind) {
		case KIND_BOOL:
			truth = p_column.bools;
			break;
		case KIND_INT:
			map(p_column.ints, truth, [](int64_t p_value) { return (uint8_t)(p_value != 0); });
			break;
		default:
			map(p_column.floats, truth, [](double p_value) { return (uint8_t)(p_value != 0); });
			break;
	}
	return truth;
}

// --- Functions -------------------------------------------------------------------

enum Signature {
	SIG_F_F, // float(float)
	SIG_FF_F,
	SIG_FFF_F,
	SIG_FFFFF_F,
	SIG_F_I, // int(float)
	SIG_I_I,
	SIG_II_I,
	SIG_III_I,
	SIG_F_B, // bool(float)
	SIG_FF_B,
	SIG_BY_TYPE, // abs, sign: the float or the int function, by argument
	SIG_ROUNDING, // floor, ceil, round: an int comes back unchanged
	SIG_MIN,
	SIG_MAX,
	SIG_CLAMP,
};

struct Function {
	const char *name;
	Signature signature;
	int arguments; // -1: two or more
	double (*f1)(double) = nullptr;
	double (*f2)(double, double) = nullptr;
	double (*f3)(double, double, double) = nullptr;
	double (*f5)(double, double, double, double, double) = nullptr;
	int64_t (*fi)(double) = nullptr;
	int64_t (*i1)(int64_t) = nullptr;
	int64_t (*i2)(int64_t, int64_t) = nullptr;
	int64_t (*i3)(int64_t, int64_t, int64_t) = nullptr;
	bool (*b1)(double) = nullptr;
	bool (*b2)(double, double) = nullptr;
};

Function float_1(const char *p_name, double (*p_function)(double)) {
	Function function{ p_name, SIG_F_F, 1 };
	function.f1 = p_function;
	return function;
}
Function float_2(const char *p_name, double (*p_function)(double, double)) {
	Function function{ p_name, SIG_FF_F, 2 };
	function.f2 = p_function;
	return function;
}
Function float_3(const char *p_name, double (*p_function)(double, double, double)) {
	Function function{ p_name, SIG_FFF_F, 3 };
	function.f3 = p_function;
	return function;
}
Function to_int_1(const char *p_name, int64_t (*p_function)(double)) {
	Function function{ p_name, SIG_F_I, 1 };
	function.fi = p_function;
	return function;
}
Function int_1(const char *p_name, int64_t (*p_function)(int64_t)) {
	Function function{ p_name, SIG_I_I, 1 };
	function.i1 = p_function;
	return function;
}
Function int_2(const char *p_name, int64_t (*p_function)(int64_t, int64_t)) {
	Function function{ p_name, SIG_II_I, 2 };
	function.i2 = p_function;
	return function;
}
Function int_3(const char *p_name, int64_t (*p_function)(int64_t, int64_t, int64_t)) {
	Function function{ p_name, SIG_III_I, 3 };
	function.i3 = p_function;
	return function;
}
Function test_1(const char *p_name, bool (*p_function)(double)) {
	Function function{ p_name, SIG_F_B, 1 };
	function.b1 = p_function;
	return function;
}
Function by_type(const char *p_name, Signature p_signature, double (*p_float)(double), int64_t (*p_int)(int64_t)) {
	Function function{ p_name, p_signature, 1 };
	function.f1 = p_float;
	function.i1 = p_int;
	return function;
}

// Every entry is a global function of the engine; the typed ones are called
// in the engine itself, so they return what Expression would get.
const std::vector<Function> &functions() {
	static const std::vector<Function> table = []() {
		std::vector<Function> entries = {
			float_1("sin", &UtilityFunctions::sin),
			float_1("cos", &UtilityFunctions::cos),
			float_1("tan", &UtilityFunctions::tan),
			float_1("sinh", &UtilityFunctions::sinh),
			float_1("cosh", &UtilityFunctions::cosh),
			float_1("tanh", &UtilityFunctions::tanh),
			float_1("asin", &UtilityFunctions::asin),
			float_1("acos", &UtilityFunctions::acos),
			float_1("atan", &UtilityFunctions::atan),
			float_1("asinh", &UtilityFunctions::asinh),
			float_1("acosh", &UtilityFunctions::acosh),
			float_1("atanh", &UtilityFunctions::atanh),
			float_1("sqrt", &UtilityFunctions::sqrt),
			float_1("floorf", &UtilityFunctions::floorf),
			float_1("ceilf", &UtilityFunctions::ceilf),
			float_1("roundf", &UtilityFunctions::roundf),
			float_1("absf", &UtilityFunctions::absf),
			float_1("signf", &UtilityFunctions::signf),
			float_1("log", &UtilityFunctions::log),
			float_1("exp", &UtilityFunctions::exp),
			float_1("deg_to_rad", &UtilityFunctions::deg_to_rad),
			float_1("rad_to_deg", &UtilityFunctions::rad_to_deg),
			float_2("atan2", &UtilityFunctions::atan2),
			float_2("fmod", &UtilityFunctions::fmod),
			float_2("fposmod", &UtilityFunctions::fposmod),
			float_2("pow", &UtilityFunctions::pow),
			float_2("snappedf", &UtilityFunctions::snappedf),
			float_2("minf", &UtilityFunctions::minf),
			float_2("maxf", &UtilityFunctions::maxf),
			float_2("pingpong", &UtilityFunctions::pingpong),
			float_3("lerpf", &UtilityFunctions::lerpf),
			float_3("inverse_lerp", &UtilityFunctions::inverse_lerp),
			float_3("smoothstep", &UtilityFunctions::smoothstep),
			float_3("clampf", &UtilityFunctions::clampf),
			float_3("wrapf", &UtilityFunctions::wrapf),
			float_3("move_toward", &UtilityFunctions::move_toward),
			to_int_1("floori", &UtilityFunctions::floori),
			to_int_1("ceili", &UtilityFunctions::ceili),
			to_int_1("roundi", &UtilityFunctions::roundi),
			int_1("absi", &UtilityFunctions::absi),
			int_1("signi", &UtilityFunctions::signi),
			int_2("posmod", &UtilityFunctions::posmod),
			int_2("mini", &UtilityFunctions::mini),
			int_2("maxi", &UtilityFunctions::maxi),
			int_3("clampi", &UtilityFunctions::clampi),
			int_3("wrapi", &UtilityFunctions::wrapi),
			test_1("is_nan", &UtilityFunctions::is_nan),
			test_1("is_inf", &UtilityFunctions::is_inf),
			test_1("is_finite", &UtilityFunctions::is_finite),
			test_1("is_zero_approx", &UtilityFunctions::is_zero_approx),
			by_type("abs", SIG_BY_TYPE, &UtilityFunctions::absf, &UtilityFunctions::absi),
			by_type("sign", SIG_BY_TYPE, &UtilityFunctions::signf, &UtilityFunctions::signi),
			by_type("floor", SIG_ROUNDING, &UtilityFunctions::floorf, nullptr),
			by_type("ceil", SIG_ROUNDING, &UtilityFunctions::ceilf, nullptr),
			by_type("round", SIG_ROUNDING, &UtilityFunctions::roundf, nullptr),
			Function{ "min", SIG_MIN, -1 },
			Function{ "max", SIG_MAX, -1 },
			Function{ "clamp", SIG_CLAMP, 3 },
		};
		Function remap{ "remap", SIG_FFFFF_F, 5 };
		remap.f5 = &UtilityFunctions::remap;
		entries.push_back(remap);
		Function approx{ "is_equal_approx", SIG_FF_B, 2 };
		approx.b2 = &UtilityFunctions::is_equal_approx;
		entries.push_back(approx);
		return entries;
	}();
	return table;
}

const Function *find_function(const String &p_name) {
	for (const Function &function : functions()) {
		if (p_name == function.name) {
			return &function;
		}
	}
	return nullptr;
}

// --- Tokens (Expression::_get_token) --------------------------------------------

enum Operator {
	OP_NONE,
	OP_NEGATE,
	OP_NOT,
	OP_MULTIPLY,
	OP_DIVIDE,
	OP_MODULE,
	OP_ADD,
	OP_SUBTRACT,
	OP_LESS,
	OP_LESS_EQUAL,
	OP_GREATER,
	OP_GREATER_EQUAL,
	OP_EQUAL,
	OP_NOT_EQUAL,
	OP_AND,
	OP_OR,
};

enum TokenType {
	TOKEN_END,
	TOKEN_OPEN,
	TOKEN_CLOSE,
	TOKEN_COMMA,
	TOKEN_PERIOD,
	TOKEN_CONSTANT,
	TOKEN_NAME,
	TOKEN_ADD,
	TOKEN_SUBTRACT, // binary minus or unary negation, by position
	TOKEN_NOT, // unary only
	TOKEN_OPERATOR, // any other operator: `op`
	TOKEN_OTHER, // outside the subset
};

struct Token {
	TokenType type = TOKEN_OTHER;
	Operator op = OP_NONE;
	Column value;
	String name;
};

struct Node {
	enum Type {
		CONSTANT,
		INPUT,
		OPERATOR,
		MEMBER,
		CALL,
		VECTOR,
	};
	Type type = CONSTANT;
	Column value;
	int input = -1;
	Operator op = OP_NONE;
	int left = -1; // also the base of a member
	int right = -1;
	int member = 0; // 0, 1, 2 for x, y, z
	const Function *function = nullptr;
	std::vector<int> arguments;
};

inline bool is_digit(char32_t p_char) {
	return p_char >= '0' && p_char <= '9';
}

inline bool is_name_start(char32_t p_char) {
	return (p_char >= 'a' && p_char <= 'z') || (p_char >= 'A' && p_char <= 'Z') || p_char == '_';
}

class Program {
public:
	Program(const String &p_text, const PackedStringArray &p_symbols, const Array &p_values, int64_t p_first_column, int64_t p_count) :
			text(p_text), symbols(p_symbols), values(p_values), first_column(p_first_column), count(p_count) {
		length = text.length();
	}

	// False when the text is outside the subset.
	bool parse() {
		root = parse_expression();
		if (failed || root < 0) {
			return false;
		}
		// The engine stops at the first token that cannot continue the
		// expression and ignores the rest; text like that is left to it.
		Token token = next_token();
		return !failed && token.type == TOKEN_END;
	}

	// False when a point cannot be computed here.
	bool run(Column &r_result) {
		r_result = evaluate(root);
		return !failed;
	}

private:
	const String &text;
	const PackedStringArray &symbols;
	const Array &values;
	const int64_t first_column;
	const int64_t count;
	int64_t length = 0;
	int64_t offset = 0;
	bool failed = false;
	int root = -1;
	std::vector<Node> nodes;

	char32_t char_at(int64_t p_offset) const {
		return p_offset >= length ? 0 : text[p_offset];
	}

	// GET_CHAR(): the end of the text reads as 0 and does not advance.
	char32_t get_char() {
		return offset >= length ? 0 : text[offset++];
	}

	int add(const Node &p_node) {
		nodes.push_back(p_node);
		return (int)nodes.size() - 1;
	}

	Token next_token() {
		Token token;
		while (true) {
			const char32_t c = get_char();
			switch (c) {
				case 0:
					token.type = TOKEN_END;
					return token;
				case '(':
					token.type = TOKEN_OPEN;
					return token;
				case ')':
					token.type = TOKEN_CLOSE;
					return token;
				case ',':
					token.type = TOKEN_COMMA;
					return token;
				case '=':
					if (char_at(offset) == '=') {
						offset++;
						token.type = TOKEN_OPERATOR;
						token.op = OP_EQUAL;
					}
					return token;
				case '!':
					if (char_at(offset) == '=') {
						offset++;
						token.type = TOKEN_OPERATOR;
						token.op = OP_NOT_EQUAL;
					} else {
						token.type = TOKEN_NOT;
					}
					return token;
				case '>':
					if (char_at(offset) == '=') {
						offset++;
						token.type = TOKEN_OPERATOR;
						token.op = OP_GREATER_EQUAL;
					} else if (char_at(offset) != '>') {
						token.type = TOKEN_OPERATOR;
						token.op = OP_GREATER;
					}
					return token;
				case '<':
					if (char_at(offset) == '=') {
						offset++;
						token.type = TOKEN_OPERATOR;
						token.op = OP_LESS_EQUAL;
					} else if (char_at(offset) != '<') {
						token.type = TOKEN_OPERATOR;
						token.op = OP_LESS;
					}
					return token;
				case '+':
					token.type = TOKEN_ADD;
					return token;
				case '-':
					token.type = TOKEN_SUBTRACT;
					return token;
				case '/':
					token.type = TOKEN_OPERATOR;
					token.op = OP_DIVIDE;
					return token;
				case '*':
					if (char_at(offset) != '*') {
						token.type = TOKEN_OPERATOR;
						token.op = OP_MULTIPLY;
					}
					return token;
				case '%':
					token.type = TOKEN_OPERATOR;
					token.op = OP_MODULE;
					return token;
				case '&':
					if (char_at(offset) == '&') {
						offset++;
						token.type = TOKEN_OPERATOR;
						token.op = OP_AND;
					}
					return token;
				case '|':
					if (char_at(offset) == '|') {
						offset++;
						token.type = TOKEN_OPERATOR;
						token.op = OP_OR;
					}
					return token;
				default:
					break;
			}
			if (c <= 32) {
				continue;
			}
			if (c > 127) {
				return token;
			}
			const char32_t next = char_at(offset);
			if (is_digit(c) || (c == '.' && is_digit(next))) {
				return number_token(c, next);
			}
			if (is_name_start(c)) {
				return name_token(c);
			}
			if (c == '.') {
				token.type = TOKEN_PERIOD;
			}
			return token;
		}
	}

	// The engine's number reader, state for state, so a literal ends where it
	// ends there. Binary and hexadecimal literals are left to the engine.
	Token number_token(char32_t p_first, char32_t p_next) {
		enum { READING_INT, READING_DEC, READING_EXP, READING_DONE };
		Token token;
		String digits;
		int reading = READING_INT;
		char32_t c = p_first;
		bool exp_sign = false;
		bool exp_beg = false;
		bool is_float = false;
		bool is_first_char = true;
		while (true) {
			switch (reading) {
				case READING_INT:
					if (is_digit(c)) {
						if (is_first_char && c == '0' && (p_next == 'b' || p_next == 'B' || p_next == 'x' || p_next == 'X')) {
							return token;
						}
					} else if (c == '.') {
						reading = READING_DEC;
						is_float = true;
					} else if (c == 'e' || c == 'E') {
						reading = READING_EXP;
						is_float = true;
					} else {
						reading = READING_DONE;
					}
					break;
				case READING_DEC:
					if (is_digit(c)) {
					} else if (c == 'e' || c == 'E') {
						reading = READING_EXP;
					} else {
						reading = READING_DONE;
					}
					break;
				case READING_EXP:
					if (is_digit(c)) {
						exp_beg = true;
					} else if ((c == '-' || c == '+') && !exp_sign && !exp_beg) {
						exp_sign = true;
					} else {
						reading = READING_DONE;
					}
					break;
			}
			if (reading == READING_DONE) {
				break;
			}
			digits += String::chr(c);
			c = get_char();
			is_first_char = false;
		}
		if (c != 0) {
			offset--;
		}
		token.type = TOKEN_CONSTANT;
		token.value = is_float ? Column::of_float(digits.to_float()) : Column::of_int(digits.to_int());
		return token;
	}

	Token name_token(char32_t p_first) {
		Token token;
		String name = String::chr(p_first);
		while (true) {
			const char32_t c = char_at(offset);
			if (c > 127) {
				// The engine continues a name with any Unicode letter.
				return token;
			}
			if (!is_name_start(c) && !is_digit(c)) {
				break;
			}
			name += String::chr(c);
			offset++;
		}
		if (name == "true" || name == "false") {
			token.type = TOKEN_CONSTANT;
			token.value = Column::of_bool(name == "true");
		} else if (name == "PI") {
			token.type = TOKEN_CONSTANT;
			token.value = Column::of_float(3.14159265358979323846264338327950288);
		} else if (name == "TAU") {
			token.type = TOKEN_CONSTANT;
			token.value = Column::of_float(6.28318530717958647692528676655900577);
		} else if (name == "not") {
			token.type = TOKEN_NOT;
		} else if (name == "or") {
			token.type = TOKEN_OPERATOR;
			token.op = OP_OR;
		} else if (name == "and") {
			token.type = TOKEN_OPERATOR;
			token.op = OP_AND;
		} else if (name == "in" || name == "null" || name == "INF" || name == "NAN" || name == "self") {
			// TOKEN_OTHER
		} else {
			token.type = TOKEN_NAME;
			token.name = name;
		}
		return token;
	}

	Token peek_token() {
		const int64_t before = offset;
		Token token = next_token();
		offset = before;
		return token;
	}

	int fail() {
		failed = true;
		return -1;
	}

	// The arguments of a call, after its '('. A comma may follow the last one.
	bool parse_arguments(std::vector<int> &r_arguments) {
		while (true) {
			int64_t before = offset;
			Token token = next_token();
			if (token.type == TOKEN_CLOSE) {
				return true;
			}
			offset = before;
			const int argument = parse_expression();
			if (failed || argument < 0) {
				return false;
			}
			r_arguments.push_back(argument);
			before = offset;
			token = next_token();
			if (token.type == TOKEN_COMMA) {
				continue;
			}
			if (token.type != TOKEN_CLOSE) {
				return false;
			}
			offset = before;
		}
	}

	// Expression::_parse_expression(): operands and operators are collected
	// in a row, then joined, lowest priority number first.
	int parse_expression() {
		struct Item {
			bool is_op = false;
			Operator op = OP_NONE;
			int node = -1;
		};
		std::vector<Item> items;

		while (true) {
			Token token = next_token();
			int operand = -1;
			switch (token.type) {
				case TOKEN_OPEN: {
					operand = parse_expression();
					if (failed || operand < 0) {
						return fail();
					}
					if (next_token().type != TOKEN_CLOSE) {
						return fail();
					}
				} break;
				case TOKEN_NAME: {
					const bool called = peek_token().type == TOKEN_OPEN;
					const Function *function = find_function(token.name);
					const bool is_vector = token.name == "Vector3";
					if (called) {
						if (function == nullptr && !is_vector) {
							return fail();
						}
						next_token();
						Node call;
						call.type = is_vector ? Node::VECTOR : Node::CALL;
						call.function = function;
						if (!parse_arguments(call.arguments)) {
							return fail();
						}
						const int given = (int)call.arguments.size();
						if (is_vector ? given != 3 : (function->arguments < 0 ? given < 2 : given != function->arguments)) {
							return fail();
						}
						operand = add(call);
					} else {
						if (function != nullptr || is_vector) {
							return fail();
						}
						Node input;
						input.type = Node::INPUT;
						for (int64_t i = 0; i < symbols.size(); i++) {
							if (symbols[i] == token.name) {
								input.input = (int)i;
								break;
							}
						}
						if (input.input < 0) {
							return fail();
						}
						operand = add(input);
					}
				} break;
				case TOKEN_CONSTANT: {
					Node constant;
					constant.type = Node::CONSTANT;
					constant.value = token.value;
					operand = add(constant);
				} break;
				case TOKEN_SUBTRACT:
				case TOKEN_NOT: {
					Item item;
					item.is_op = true;
					item.op = token.type == TOKEN_SUBTRACT ? OP_NEGATE : OP_NOT;
					items.push_back(item);
					continue;
				}
				default:
					return fail();
			}

			// Members of the operand.
			while (true) {
				const int64_t before = offset;
				token = next_token();
				if (token.type != TOKEN_PERIOD) {
					offset = before;
					break;
				}
				token = next_token();
				if (token.type != TOKEN_NAME || peek_token().type == TOKEN_OPEN) {
					return fail();
				}
				Node member;
				member.type = Node::MEMBER;
				member.left = operand;
				if (token.name == "x") {
					member.member = 0;
				} else if (token.name == "y") {
					member.member = 1;
				} else if (token.name == "z") {
					member.member = 2;
				} else {
					return fail();
				}
				operand = add(member);
			}

			Item item;
			item.node = operand;
			items.push_back(item);

			// An operator continues the expression; anything else ends it.
			const int64_t before = offset;
			token = next_token();
			Operator op = OP_NONE;
			switch (token.type) {
				case TOKEN_OPERATOR:
					op = token.op;
					break;
				case TOKEN_ADD:
					op = OP_ADD;
					break;
				case TOKEN_SUBTRACT:
					op = OP_SUBTRACT;
					break;
				case TOKEN_END:
				case TOKEN_CLOSE:
				case TOKEN_COMMA:
					break;
				default:
					// `not`, a period, a name, a constant or something
					// outside the subset.
					return fail();
			}
			if (op == OP_NONE) {
				offset = before;
				break;
			}
			Item joint;
			joint.is_op = true;
			joint.op = op;
			items.push_back(joint);
		}

		while (items.size() > 1) {
			int next_op = -1;
			int min_priority = 0xFFFFF;
			bool is_unary = false;
			for (int i = 0; i < (int)items.size(); i++) {
				if (!items[i].is_op) {
					continue;
				}
				int priority;
				bool unary = false;
				switch (items[i].op) {
					case OP_NEGATE:
						priority = 2;
						unary = true;
						break;
					case OP_MULTIPLY:
					case OP_DIVIDE:
					case OP_MODULE:
						priority = 3;
						break;
					case OP_ADD:
					case OP_SUBTRACT:
						priority = 4;
						break;
					case OP_LESS:
					case OP_LESS_EQUAL:
					case OP_GREATER:
					case OP_GREATER_EQUAL:
					case OP_EQUAL:
					case OP_NOT_EQUAL:
						priority = 9;
						break;
					case OP_NOT:
						priority = 12;
						unary = true;
						break;
					case OP_AND:
						priority = 13;
						break;
					case OP_OR:
						priority = 14;
						break;
					default:
						return fail();
				}
				if (priority < min_priority) {
					next_op = i;
					min_priority = priority;
					is_unary = unary;
				}
			}
			if (next_op == -1) {
				return fail();
			}
			if (is_unary) {
				int operand = next_op;
				while (items[operand].is_op) {
					operand++;
					if (operand == (int)items.size()) {
						return fail();
					}
				}
				// Every unary operator in front of the operand, innermost first.
				for (int i = operand - 1; i >= next_op; i--) {
					Node unary;
					unary.type = Node::OPERATOR;
					unary.op = items[i].op;
					unary.left = items[i + 1].node;
					items[i].is_op = false;
					items[i].node = add(unary);
					items.erase(items.begin() + i + 1);
				}
			} else {
				if (next_op < 1 || next_op >= (int)items.size() - 1 || items[next_op - 1].is_op || items[next_op + 1].is_op) {
					return fail();
				}
				Node binary;
				binary.type = Node::OPERATOR;
				binary.op = items[next_op].op;
				binary.left = items[next_op - 1].node;
				binary.right = items[next_op + 1].node;
				items[next_op - 1].node = add(binary);
				items.erase(items.begin() + next_op, items.begin() + next_op + 2);
			}
		}
		if (items.empty() || items[0].is_op) {
			return fail();
		}
		return items[0].node;
	}

	// --- Evaluation ---------------------------------------------------------------

	Column give_up() {
		failed = true;
		return Column();
	}

	// An input as the expression sees it: what GDScript reads from the
	// container (a byte of a Bool stream is an int) or the argument itself.
	Column input(int p_index) {
		if (p_index == 0) {
			Column indices;
			indices.kind = KIND_INT;
			indices.ints.resize((size_t)count);
			for (int64_t i = 0; i < count; i++) {
				indices.ints[(size_t)i] = i;
			}
			return indices;
		}
		if (p_index == 1) {
			return Column::of_int(count);
		}
		if (p_index >= values.size()) {
			return give_up();
		}
		const Variant value = values[p_index];
		if (p_index < first_column) {
			switch (value.get_type()) {
				case Variant::BOOL:
					return Column::of_bool(value);
				case Variant::INT:
					return Column::of_int(value);
				case Variant::FLOAT:
					return Column::of_float(value);
				case Variant::VECTOR3:
					return Column::of_vector(value);
				default:
					return give_up();
			}
		}
		Column column;
		switch (value.get_type()) {
			case Variant::PACKED_BYTE_ARRAY:
				column.kind = KIND_INT;
				load<PackedByteArray, int64_t>(value, column.ints);
				break;
			case Variant::PACKED_INT32_ARRAY:
				column.kind = KIND_INT;
				load<PackedInt32Array, int64_t>(value, column.ints);
				break;
			case Variant::PACKED_INT64_ARRAY:
				column.kind = KIND_INT;
				load<PackedInt64Array, int64_t>(value, column.ints);
				break;
			case Variant::PACKED_FLOAT32_ARRAY:
				column.kind = KIND_FLOAT;
				load<PackedFloat32Array, double>(value, column.floats);
				break;
			case Variant::PACKED_FLOAT64_ARRAY:
				column.kind = KIND_FLOAT;
				load<PackedFloat64Array, double>(value, column.floats);
				break;
			case Variant::PACKED_VECTOR3_ARRAY:
				column.kind = KIND_VECTOR;
				load<PackedVector3Array, Vector3>(value, column.vectors);
				break;
			default:
				return give_up();
		}
		return column;
	}

	// One value per point, or the single value of a one-element stream.
	template <typename PackedArray, typename T>
	void load(const Variant &p_container, std::vector<T> &r_values) {
		const PackedArray packed = p_container;
		const int64_t held = packed.size();
		if (held != 1 && held != count) {
			failed = true;
			r_values.assign(1, T());
			return;
		}
		const auto *from = packed.ptr();
		r_values.resize((size_t)held);
		for (int64_t i = 0; i < held; i++) {
			r_values[(size_t)i] = (T)from[i];
		}
	}

	Column evaluate(int p_node) {
		if (failed || p_node < 0) {
			return give_up();
		}
		const Node &node = nodes[(size_t)p_node];
		switch (node.type) {
			case Node::CONSTANT:
				return node.value;
			case Node::INPUT:
				return input(node.input);
			case Node::MEMBER: {
				const Column base = evaluate(node.left);
				if (failed || base.kind != KIND_VECTOR) {
					return give_up();
				}
				Column component;
				component.kind = KIND_FLOAT;
				const int axis = node.member;
				map(base.vectors, component.floats, [axis](const Vector3 &p_value) { return (double)p_value[axis]; });
				return component;
			}
			case Node::VECTOR:
				return make_vector(node);
			case Node::CALL:
				return call(node);
			case Node::OPERATOR:
				break;
		}
		const Column a = evaluate(node.left);
		if (failed) {
			return give_up();
		}
		if (node.right < 0) {
			return unary(node.op, a);
		}
		const Column b = evaluate(node.right);
		if (failed) {
			return give_up();
		}
		return binary(node.op, a, b);
	}

	Column unary(Operator p_op, const Column &p_a) {
		Column result;
		if (p_op == OP_NOT) {
			if (p_a.kind == KIND_VECTOR) {
				return give_up();
			}
			result.kind = KIND_BOOL;
			map(truth_of(p_a), result.bools, [](uint8_t p_value) { return (uint8_t)(p_value == 0); });
			return result;
		}
		result.kind = p_a.kind;
		switch (p_a.kind) {
			case KIND_INT:
				map(p_a.ints, result.ints, [](int64_t p_value) { return (int64_t)(0 - (uint64_t)p_value); });
				break;
			case KIND_FLOAT:
				map(p_a.floats, result.floats, [](double p_value) { return -p_value; });
				break;
			case KIND_VECTOR:
				map(p_a.vectors, result.vectors, [](const Vector3 &p_value) { return Vector3(-p_value.x, -p_value.y, -p_value.z); });
				break;
			default:
				return give_up();
		}
		return result;
	}

	Column binary(Operator p_op, const Column &p_a, const Column &p_b) {
		Column result;
		switch (p_op) {
			case OP_AND:
			case OP_OR: {
				if (p_a.kind == KIND_VECTOR || p_b.kind == KIND_VECTOR) {
					return give_up();
				}
				result.kind = KIND_BOOL;
				const bool both = p_op == OP_AND;
				zip(truth_of(p_a), truth_of(p_b), result.bools, [both](uint8_t p_x, uint8_t p_y) {
					return (uint8_t)(both ? (p_x && p_y) : (p_x || p_y));
				});
				return result;
			}
			case OP_EQUAL:
			case OP_NOT_EQUAL:
			case OP_LESS:
			case OP_LESS_EQUAL:
			case OP_GREATER:
			case OP_GREATER_EQUAL:
				return compare(p_op, p_a, p_b);
			default:
				break;
		}

		// Arithmetic.
		if (p_a.kind == KIND_INT && p_b.kind == KIND_INT) {
			result.kind = KIND_INT;
			bool undefined = false;
			switch (p_op) {
				case OP_ADD:
					zip(p_a.ints, p_b.ints, result.ints, [](int64_t p_x, int64_t p_y) { return (int64_t)((uint64_t)p_x + (uint64_t)p_y); });
					break;
				case OP_SUBTRACT:
					zip(p_a.ints, p_b.ints, result.ints, [](int64_t p_x, int64_t p_y) { return (int64_t)((uint64_t)p_x - (uint64_t)p_y); });
					break;
				case OP_MULTIPLY:
					zip(p_a.ints, p_b.ints, result.ints, [](int64_t p_x, int64_t p_y) { return (int64_t)((uint64_t)p_x * (uint64_t)p_y); });
					break;
				case OP_DIVIDE:
				case OP_MODULE: {
					const bool divide = p_op == OP_DIVIDE;
					zip(p_a.ints, p_b.ints, result.ints, [divide, &undefined](int64_t p_x, int64_t p_y) {
						// Zero is an error of the expression; the other case has no answer in C++.
						if (p_y == 0 || (p_y == -1 && p_x == std::numeric_limits<int64_t>::min())) {
							undefined = true;
							return (int64_t)0;
						}
						return divide ? p_x / p_y : p_x % p_y;
					});
				} break;
				default:
					return give_up();
			}
			if (undefined) {
				return give_up();
			}
			return result;
		}
		if (p_a.is_number() && p_b.is_number()) {
			std::vector<double> scratch_a;
			std::vector<double> scratch_b;
			const std::vector<double> &x = floats_of(p_a, scratch_a);
			const std::vector<double> &y = floats_of(p_b, scratch_b);
			result.kind = KIND_FLOAT;
			switch (p_op) {
				case OP_ADD:
					zip(x, y, result.floats, [](double p_x, double p_y) { return p_x + p_y; });
					break;
				case OP_SUBTRACT:
					zip(x, y, result.floats, [](double p_x, double p_y) { return p_x - p_y; });
					break;
				case OP_MULTIPLY:
					zip(x, y, result.floats, [](double p_x, double p_y) { return p_x * p_y; });
					break;
				case OP_DIVIDE:
					zip(x, y, result.floats, [](double p_x, double p_y) { return p_x / p_y; });
					break;
				default:
					return give_up();
			}
			return result;
		}

		result.kind = KIND_VECTOR;
		if (p_a.kind == KIND_VECTOR && p_b.kind == KIND_VECTOR) {
			switch (p_op) {
				case OP_ADD:
					zip(p_a.vectors, p_b.vectors, result.vectors, [](const Vector3 &p_x, const Vector3 &p_y) { return Vector3(p_x.x + p_y.x, p_x.y + p_y.y, p_x.z + p_y.z); });
					break;
				case OP_SUBTRACT:
					zip(p_a.vectors, p_b.vectors, result.vectors, [](const Vector3 &p_x, const Vector3 &p_y) { return Vector3(p_x.x - p_y.x, p_x.y - p_y.y, p_x.z - p_y.z); });
					break;
				case OP_MULTIPLY:
					zip(p_a.vectors, p_b.vectors, result.vectors, [](const Vector3 &p_x, const Vector3 &p_y) { return Vector3(p_x.x * p_y.x, p_x.y * p_y.y, p_x.z * p_y.z); });
					break;
				case OP_DIVIDE:
					zip(p_a.vectors, p_b.vectors, result.vectors, [](const Vector3 &p_x, const Vector3 &p_y) { return Vector3(p_x.x / p_y.x, p_x.y / p_y.y, p_x.z / p_y.z); });
					break;
				default:
					return give_up();
			}
			return result;
		}
		// A Vector3 and a number: the number is narrowed to 32 bits first.
		if (p_a.kind == KIND_VECTOR && p_b.is_number()) {
			if (p_op == OP_MULTIPLY) {
				zip(p_a.vectors, scalars_of(p_b), result.vectors, [](const Vector3 &p_x, real_t p_y) { return Vector3(p_x.x * p_y, p_x.y * p_y, p_x.z * p_y); });
				return result;
			}
			if (p_op == OP_DIVIDE) {
				zip(p_a.vectors, scalars_of(p_b), result.vectors, [](const Vector3 &p_x, real_t p_y) { return Vector3(p_x.x / p_y, p_x.y / p_y, p_x.z / p_y); });
				return result;
			}
			return give_up();
		}
		if (p_a.is_number() && p_b.kind == KIND_VECTOR && p_op == OP_MULTIPLY) {
			zip(scalars_of(p_a), p_b.vectors, result.vectors, [](real_t p_x, const Vector3 &p_y) { return Vector3(p_y.x * p_x, p_y.y * p_x, p_y.z * p_x); });
			return result;
		}
		return give_up();
	}

	template <typename A, typename B>
	void compare_values(Operator p_op, const std::vector<A> &p_a, const std::vector<B> &p_b, std::vector<uint8_t> &r_out) {
		switch (p_op) {
			case OP_EQUAL:
				zip(p_a, p_b, r_out, [](const A &p_x, const B &p_y) { return (uint8_t)(p_x == p_y); });
				break;
			case OP_NOT_EQUAL:
				zip(p_a, p_b, r_out, [](const A &p_x, const B &p_y) { return (uint8_t)(p_x != p_y); });
				break;
			case OP_LESS:
				zip(p_a, p_b, r_out, [](const A &p_x, const B &p_y) { return (uint8_t)(p_x < p_y); });
				break;
			case OP_LESS_EQUAL:
				zip(p_a, p_b, r_out, [](const A &p_x, const B &p_y) { return (uint8_t)(p_x <= p_y); });
				break;
			case OP_GREATER:
				zip(p_a, p_b, r_out, [](const A &p_x, const B &p_y) { return (uint8_t)(p_x > p_y); });
				break;
			default:
				zip(p_a, p_b, r_out, [](const A &p_x, const B &p_y) { return (uint8_t)(p_x >= p_y); });
				break;
		}
	}

	Column compare(Operator p_op, const Column &p_a, const Column &p_b) {
		Column result;
		result.kind = KIND_BOOL;
		const bool equality = p_op == OP_EQUAL || p_op == OP_NOT_EQUAL;
		if (p_a.kind == KIND_INT && p_b.kind == KIND_INT) {
			compare_values(p_op, p_a.ints, p_b.ints, result.bools);
		} else if (p_a.is_number() && p_b.is_number()) {
			// An int next to a float is compared as a double.
			std::vector<double> scratch_a;
			std::vector<double> scratch_b;
			compare_values(p_op, floats_of(p_a, scratch_a), floats_of(p_b, scratch_b), result.bools);
		} else if (equality && p_a.kind == KIND_BOOL && p_b.kind == KIND_BOOL) {
			compare_values(p_op, p_a.bools, p_b.bools, result.bools);
		} else if (equality && p_a.kind == KIND_VECTOR && p_b.kind == KIND_VECTOR) {
			const bool same = p_op == OP_EQUAL;
			zip(p_a.vectors, p_b.vectors, result.bools, [same](const Vector3 &p_x, const Vector3 &p_y) {
				const bool equal = p_x.x == p_y.x && p_x.y == p_y.y && p_x.z == p_y.z;
				return (uint8_t)(same ? equal : !equal);
			});
		} else {
			return give_up();
		}
		return result;
	}

	Column make_vector(const Node &p_node) {
		std::vector<double> parts[3];
		size_t held = 1;
		for (int axis = 0; axis < 3; axis++) {
			const Column part = evaluate(p_node.arguments[(size_t)axis]);
			if (failed || !part.is_number()) {
				return give_up();
			}
			std::vector<double> scratch;
			parts[axis] = floats_of(part, scratch);
			held = std::max(held, parts[axis].size());
		}
		Column result;
		result.kind = KIND_VECTOR;
		result.vectors.resize(held);
		for (size_t k = 0; k < held; k++) {
			result.vectors[k] = Vector3(
					(real_t)parts[0][parts[0].size() > 1 ? k : 0],
					(real_t)parts[1][parts[1].size() > 1 ? k : 0],
					(real_t)parts[2][parts[2].size() > 1 ? k : 0]);
		}
		return result;
	}

	Column call(const Node &p_node) {
		const Function &function = *p_node.function;
		std::vector<Column> given;
		for (int argument : p_node.arguments) {
			given.push_back(evaluate(argument));
			if (failed) {
				return give_up();
			}
		}
		size_t held = 1;
		bool all_ints = true;
		bool all_floats = true;
		for (const Column &argument : given) {
			if (!argument.is_number()) {
				return give_up();
			}
			all_ints = all_ints && argument.kind == KIND_INT;
			all_floats = all_floats && argument.kind == KIND_FLOAT;
			held = std::max(held, argument.kind == KIND_INT ? argument.ints.size() : argument.floats.size());
		}

		Signature signature = function.signature;
		if (signature == SIG_BY_TYPE || signature == SIG_ROUNDING) {
			if (given[0].kind == KIND_INT) {
				if (signature == SIG_ROUNDING) {
					return given[0];
				}
				signature = SIG_I_I;
			} else {
				signature = SIG_F_F;
			}
		}

		Column result;
		switch (signature) {
			case SIG_MIN:
			case SIG_MAX:
			case SIG_CLAMP:
				// With an int next to a float the engine returns whichever
				// argument wins, so the type would change from point to point.
				if (all_ints) {
					result.kind = KIND_INT;
					choose(signature, given, held, result.ints, [](const Column &p_column) -> const std::vector<int64_t> & { return p_column.ints; });
				} else if (all_floats) {
					result.kind = KIND_FLOAT;
					choose(signature, given, held, result.floats, [](const Column &p_column) -> const std::vector<double> & { return p_column.floats; });
				} else {
					return give_up();
				}
				return result;
			case SIG_I_I:
			case SIG_II_I:
			case SIG_III_I: {
				if (!all_ints) {
					return give_up();
				}
				result.kind = KIND_INT;
				result.ints.resize(held);
				const std::vector<int64_t> &x = given[0].ints;
				const size_t step_x = x.size() > 1 ? 1 : 0;
				if (signature == SIG_I_I) {
					for (size_t k = 0; k < held; k++) {
						result.ints[k] = function.i1(x[k * step_x]);
					}
					return result;
				}
				const std::vector<int64_t> &y = given[1].ints;
				const size_t step_y = y.size() > 1 ? 1 : 0;
				if (signature == SIG_II_I) {
					const bool divides = String(function.name) == "posmod";
					for (size_t k = 0; k < held; k++) {
						const int64_t divisor = y[k * step_y];
						if (divides && (divisor == 0 || (divisor == -1 && x[k * step_x] == std::numeric_limits<int64_t>::min()))) {
							return give_up();
						}
						result.ints[k] = function.i2(x[k * step_x], divisor);
					}
					return result;
				}
				const std::vector<int64_t> &z = given[2].ints;
				const size_t step_z = z.size() > 1 ? 1 : 0;
				for (size_t k = 0; k < held; k++) {
					result.ints[k] = function.i3(x[k * step_x], y[k * step_y], z[k * step_z]);
				}
				return result;
			}
			default:
				break;
		}

		// The rest take floats; an int argument is converted as a call does.
		std::vector<std::vector<double>> scratch(given.size());
		std::vector<const std::vector<double> *> inputs;
		std::vector<size_t> steps;
		for (size_t i = 0; i < given.size(); i++) {
			inputs.push_back(&floats_of(given[i], scratch[i]));
			steps.push_back(inputs[i]->size() > 1 ? 1 : 0);
		}
		auto at = [&inputs, &steps](size_t p_argument, size_t p_point) {
			return (*inputs[p_argument])[p_point * steps[p_argument]];
		};
		switch (signature) {
			case SIG_F_F:
				result.kind = KIND_FLOAT;
				result.floats.resize(held);
				for (size_t k = 0; k < held; k++) {
					result.floats[k] = function.f1(at(0, k));
				}
				break;
			case SIG_FF_F:
				result.kind = KIND_FLOAT;
				result.floats.resize(held);
				for (size_t k = 0; k < held; k++) {
					result.floats[k] = function.f2(at(0, k), at(1, k));
				}
				break;
			case SIG_FFF_F:
				result.kind = KIND_FLOAT;
				result.floats.resize(held);
				for (size_t k = 0; k < held; k++) {
					result.floats[k] = function.f3(at(0, k), at(1, k), at(2, k));
				}
				break;
			case SIG_FFFFF_F:
				result.kind = KIND_FLOAT;
				result.floats.resize(held);
				for (size_t k = 0; k < held; k++) {
					result.floats[k] = function.f5(at(0, k), at(1, k), at(2, k), at(3, k), at(4, k));
				}
				break;
			case SIG_F_I:
				result.kind = KIND_INT;
				result.ints.resize(held);
				for (size_t k = 0; k < held; k++) {
					result.ints[k] = function.fi(at(0, k));
				}
				break;
			case SIG_F_B:
				result.kind = KIND_BOOL;
				result.bools.resize(held);
				for (size_t k = 0; k < held; k++) {
					result.bools[k] = function.b1(at(0, k)) ? 1 : 0;
				}
				break;
			case SIG_FF_B:
				result.kind = KIND_BOOL;
				result.bools.resize(held);
				for (size_t k = 0; k < held; k++) {
					result.bools[k] = function.b2(at(0, k), at(1, k)) ? 1 : 0;
				}
				break;
			default:
				return give_up();
		}
		return result;
	}

	// min, max and clamp of arguments of one type, with the comparisons and
	// the order the engine uses (so a NaN behaves as it does there).
	template <typename T, typename Get>
	void choose(Signature p_signature, const std::vector<Column> &p_given, size_t p_held, std::vector<T> &r_out, Get p_get) {
		r_out.resize(p_held);
		for (size_t k = 0; k < p_held; k++) {
			auto at = [&](size_t p_argument) {
				const std::vector<T> &values = p_get(p_given[p_argument]);
				return values[values.size() > 1 ? k : 0];
			};
			T chosen = at(0);
			if (p_signature == SIG_CLAMP) {
				if (chosen < at(1)) {
					chosen = at(1);
				}
				if (chosen > at(2)) {
					chosen = at(2);
				}
			} else {
				for (size_t i = 1; i < p_given.size(); i++) {
					const T other = at(i);
					if (p_signature == SIG_MIN ? chosen > other : chosen < other) {
						chosen = other;
					}
				}
			}
			r_out[k] = chosen;
		}
	}
};

// LoomData.DataType.
const int64_t TYPE_BOOL = 0;
const int64_t TYPE_INT = 1;
const int64_t TYPE_FLOAT = 2;
const int64_t TYPE_VECTOR = 3;
const int64_t TYPE_INT64 = 13;
const int64_t TYPE_DOUBLE = 14;

// The stream container of `p_count` values; a single value fills it.
template <typename PackedArray, typename T, typename Convert>
PackedArray packed_from(const std::vector<T> &p_values, int64_t p_count, Convert p_convert) {
	PackedArray packed;
	packed.resize(p_count);
	auto *to = packed.ptrw();
	const size_t step = p_values.size() > 1 ? 1 : 0;
	for (int64_t i = 0; i < p_count; i++) {
		to[i] = p_convert(p_values[(size_t)i * step]);
	}
	return packed;
}

} // namespace

Array LoomKernels::evaluate_expression(const String &p_text, const PackedStringArray &p_symbols, const Array &p_values,
		int64_t p_first_column, int64_t p_count, int64_t p_existing_type) {
	Array answer;
	if (p_count <= 0 || p_symbols.size() != p_values.size() || p_first_column < 2 || p_first_column > p_values.size()) {
		return answer;
	}
	Program program(p_text, p_symbols, p_values, p_first_column, p_count);
	Column result;
	if (!program.parse() || !program.run(result)) {
		return answer;
	}
	// A result written over a numeric stream takes that stream's type; only
	// the conversions that keep the kind of number are done here.
	int64_t stored = -1;
	Variant container;
	switch (result.kind) {
		case KIND_BOOL:
			if (p_existing_type == -1 || p_existing_type == TYPE_BOOL) {
				stored = TYPE_BOOL;
				container = packed_from<PackedByteArray>(result.bools, p_count, [](uint8_t p_value) { return (uint8_t)(p_value ? 1 : 0); });
			}
			break;
		case KIND_INT:
			if (p_existing_type == -1 || p_existing_type == TYPE_INT) {
				stored = TYPE_INT;
				container = packed_from<PackedInt32Array>(result.ints, p_count, [](int64_t p_value) { return (int32_t)(uint32_t)(uint64_t)p_value; });
			} else if (p_existing_type == TYPE_INT64) {
				stored = TYPE_INT64;
				container = packed_from<PackedInt64Array>(result.ints, p_count, [](int64_t p_value) { return p_value; });
			}
			break;
		case KIND_FLOAT:
			if (p_existing_type == -1 || p_existing_type == TYPE_FLOAT) {
				stored = TYPE_FLOAT;
				container = packed_from<PackedFloat32Array>(result.floats, p_count, [](double p_value) { return (float)p_value; });
			} else if (p_existing_type == TYPE_DOUBLE) {
				stored = TYPE_DOUBLE;
				container = packed_from<PackedFloat64Array>(result.floats, p_count, [](double p_value) { return p_value; });
			}
			break;
		case KIND_VECTOR:
			stored = TYPE_VECTOR;
			container = packed_from<PackedVector3Array>(result.vectors, p_count, [](const Vector3 &p_value) { return p_value; });
			break;
	}
	if (stored < 0) {
		return answer;
	}
	answer.push_back(stored);
	answer.push_back(container);
	return answer;
}
