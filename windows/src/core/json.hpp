#pragma once

#include <cctype>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <map>
#include <stdexcept>
#include <string>
#include <variant>
#include <vector>

namespace muziko::json {

struct Value;
using Object = std::map<std::string, Value>;
using Array = std::vector<Value>;

struct Value {
  using Variant = std::variant<std::nullptr_t, bool, double, std::string, Array, Object>;
  Variant data{nullptr};

  Value() = default;
  Value(std::nullptr_t) : data(nullptr) {}
  Value(bool b) : data(b) {}
  Value(int i) : data(static_cast<double>(i)) {}
  Value(int64_t i) : data(static_cast<double>(i)) {}
  Value(double d) : data(d) {}
  Value(const char* s) : data(s ? std::string(s) : std::string()) {}
  Value(std::string s) : data(std::move(s)) {}
  Value(Array a) : data(std::move(a)) {}
  Value(Object o) : data(std::move(o)) {}

  bool is_null() const { return std::holds_alternative<std::nullptr_t>(data); }
  bool is_bool() const { return std::holds_alternative<bool>(data); }
  bool is_number() const { return std::holds_alternative<double>(data); }
  bool is_string() const { return std::holds_alternative<std::string>(data); }
  bool is_array() const { return std::holds_alternative<Array>(data); }
  bool is_object() const { return std::holds_alternative<Object>(data); }

  std::string as_string(const std::string& fallback = "") const {
    if (auto p = std::get_if<std::string>(&data)) return *p;
    return fallback;
  }

  bool as_bool(bool fallback = false) const {
    if (auto p = std::get_if<bool>(&data)) return *p;
    return fallback;
  }

  double as_double(double fallback = 0.0) const {
    if (auto p = std::get_if<double>(&data)) return *p;
    return fallback;
  }

  int64_t as_int64(int64_t fallback = 0) const {
    if (auto p = std::get_if<double>(&data)) return static_cast<int64_t>(*p);
    return fallback;
  }

  int as_int(int fallback = 0) const {
    return static_cast<int>(as_int64(fallback));
  }

  const Array* as_array() const { return std::get_if<Array>(&data); }
  const Object* as_object() const { return std::get_if<Object>(&data); }

  const Value* get(const std::string& key) const {
    if (auto obj = as_object()) {
      auto it = obj->find(key);
      if (it != obj->end()) return &it->second;
    }
    return nullptr;
  }

  std::string str(const std::string& key, const std::string& fallback = "") const {
    if (auto v = get(key)) return v->as_string(fallback);
    return fallback;
  }

  bool boolean(const std::string& key, bool fallback = false) const {
    if (auto v = get(key)) return v->as_bool(fallback);
    return fallback;
  }

  int integer(const std::string& key, int fallback = 0) const {
    if (auto v = get(key)) return v->as_int(fallback);
    return fallback;
  }

  int64_t int64(const std::string& key, int64_t fallback = 0) const {
    if (auto v = get(key)) return v->as_int64(fallback);
    return fallback;
  }

  double number(const std::string& key, double fallback = 0.0) const {
    if (auto v = get(key)) return v->as_double(fallback);
    return fallback;
  }
};

namespace detail {

inline void append_utf8(std::string& out, uint32_t cp) {
  if (cp <= 0x7F) {
    out.push_back(static_cast<char>(cp));
  } else if (cp <= 0x7FF) {
    out.push_back(static_cast<char>(0xC0 | ((cp >> 6) & 0x1F)));
    out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
  } else if (cp <= 0xFFFF) {
    out.push_back(static_cast<char>(0xE0 | ((cp >> 12) & 0x0F)));
    out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
  } else {
    out.push_back(static_cast<char>(0xF0 | ((cp >> 18) & 0x07)));
    out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
  }
}

class Parser {
 public:
  explicit Parser(const std::string& src) : s_(src) {}

  bool parse(Value& out) {
    skip_ws();
    if (!parse_value(out, 0)) return false;
    skip_ws();
    return pos_ == s_.size();
  }

 private:
  static constexpr int kMaxDepth = 128;
  const std::string& s_;
  size_t pos_ = 0;

  void skip_ws() {
    while (pos_ < s_.size() &&
           (s_[pos_] == ' ' || s_[pos_] == '\t' || s_[pos_] == '\r' || s_[pos_] == '\n')) {
      ++pos_;
    }
  }

  bool parse_value(Value& out, int depth) {
    if (depth > kMaxDepth) return false;
    skip_ws();
    if (pos_ >= s_.size()) return false;
    char c = s_[pos_];
    if (c == '{') return parse_object(out, depth + 1);
    if (c == '[') return parse_array(out, depth + 1);
    if (c == '"') {
      std::string str;
      if (!parse_string(str)) return false;
      out = Value(std::move(str));
      return true;
    }
    if (c == 't' && s_.compare(pos_, 4, "true") == 0) {
      pos_ += 4;
      out = Value(true);
      return true;
    }
    if (c == 'f' && s_.compare(pos_, 5, "false") == 0) {
      pos_ += 5;
      out = Value(false);
      return true;
    }
    if (c == 'n' && s_.compare(pos_, 4, "null") == 0) {
      pos_ += 4;
      out = Value(nullptr);
      return true;
    }
    if (c == '-' || std::isdigit(static_cast<unsigned char>(c))) {
      return parse_number(out);
    }
    return false;
  }

  bool parse_hex4(uint32_t& code) {
    if (pos_ + 4 > s_.size()) return false;
    code = 0;
    for (int i = 0; i < 4; ++i) {
      char c = s_[pos_++];
      code <<= 4;
      if (c >= '0' && c <= '9') code |= static_cast<uint32_t>(c - '0');
      else if (c >= 'a' && c <= 'f') code |= static_cast<uint32_t>(c - 'a' + 10);
      else if (c >= 'A' && c <= 'F') code |= static_cast<uint32_t>(c - 'A' + 10);
      else return false;
    }
    return true;
  }

  bool parse_string(std::string& out) {
    if (pos_ >= s_.size() || s_[pos_] != '"') return false;
    ++pos_;
    out.clear();
    while (pos_ < s_.size()) {
      char c = s_[pos_++];
      if (c == '"') return true;
      if (c == '\\') {
        if (pos_ >= s_.size()) return false;
        char esc = s_[pos_++];
        switch (esc) {
          case '"': out.push_back('"'); break;
          case '\\': out.push_back('\\'); break;
          case '/': out.push_back('/'); break;
          case 'b': out.push_back('\b'); break;
          case 'f': out.push_back('\f'); break;
          case 'n': out.push_back('\n'); break;
          case 'r': out.push_back('\r'); break;
          case 't': out.push_back('\t'); break;
          case 'u': {
            uint32_t cp = 0;
            if (!parse_hex4(cp)) return false;
            if (cp >= 0xD800 && cp <= 0xDBFF) {
              if (pos_ + 2 <= s_.size() && s_[pos_] == '\\' && s_[pos_ + 1] == 'u') {
                size_t saved = pos_;
                pos_ += 2;
                uint32_t low = 0;
                if (!parse_hex4(low)) return false;
                if (low >= 0xDC00 && low <= 0xDFFF) {
                  cp = 0x10000 + (((cp - 0xD800) << 10) | (low - 0xDC00));
                } else {
                  pos_ = saved;
                  cp = 0xFFFD;
                }
              } else {
                cp = 0xFFFD;
              }
            } else if (cp >= 0xDC00 && cp <= 0xDFFF) {
              cp = 0xFFFD;
            }
            append_utf8(out, cp);
            break;
          }
          default: return false;
        }
      } else if (static_cast<unsigned char>(c) < 0x20) {
        return false;
      } else {
        out.push_back(c);
      }
    }
    return false;
  }

  bool parse_number(Value& out) {
    size_t p = pos_;
    if (p < s_.size() && s_[p] == '-') ++p;
    if (p >= s_.size()) return false;
    if (s_[p] == '0') {
      ++p;
      if (p < s_.size() && std::isdigit(static_cast<unsigned char>(s_[p]))) return false;
    } else if (std::isdigit(static_cast<unsigned char>(s_[p]))) {
      while (p < s_.size() && std::isdigit(static_cast<unsigned char>(s_[p]))) ++p;
    } else {
      return false;
    }
    if (p < s_.size() && s_[p] == '.') {
      ++p;
      if (p >= s_.size() || !std::isdigit(static_cast<unsigned char>(s_[p]))) return false;
      while (p < s_.size() && std::isdigit(static_cast<unsigned char>(s_[p]))) ++p;
    }
    if (p < s_.size() && (s_[p] == 'e' || s_[p] == 'E')) {
      ++p;
      if (p < s_.size() && (s_[p] == '+' || s_[p] == '-')) ++p;
      if (p >= s_.size() || !std::isdigit(static_cast<unsigned char>(s_[p]))) return false;
      while (p < s_.size() && std::isdigit(static_cast<unsigned char>(s_[p]))) ++p;
    }
    std::string tok = s_.substr(pos_, p - pos_);
    char* end = nullptr;
    double val = std::strtod(tok.c_str(), &end);
    if (end != tok.c_str() + tok.size() || !std::isfinite(val)) return false;
    pos_ = p;
    out = Value(val);
    return true;
  }

  bool parse_array(Value& out, int depth) {
    ++pos_;  // '['
    Array arr;
    skip_ws();
    if (pos_ < s_.size() && s_[pos_] == ']') {
      ++pos_;
      out = Value(std::move(arr));
      return true;
    }
    while (true) {
      Value elem;
      if (!parse_value(elem, depth)) return false;
      arr.push_back(std::move(elem));
      skip_ws();
      if (pos_ >= s_.size()) return false;
      if (s_[pos_] == ']') {
        ++pos_;
        out = Value(std::move(arr));
        return true;
      }
      if (s_[pos_] != ',') return false;
      ++pos_;
    }
  }

  bool parse_object(Value& out, int depth) {
    ++pos_;  // '{'
    Object obj;
    skip_ws();
    if (pos_ < s_.size() && s_[pos_] == '}') {
      ++pos_;
      out = Value(std::move(obj));
      return true;
    }
    while (true) {
      skip_ws();
      std::string key;
      if (!parse_string(key)) return false;
      skip_ws();
      if (pos_ >= s_.size() || s_[pos_] != ':') return false;
      ++pos_;
      Value val;
      if (!parse_value(val, depth)) return false;
      obj[std::move(key)] = std::move(val);
      skip_ws();
      if (pos_ >= s_.size()) return false;
      if (s_[pos_] == '}') {
        ++pos_;
        out = Value(std::move(obj));
        return true;
      }
      if (s_[pos_] != ',') return false;
      ++pos_;
    }
  }
};

inline void dump_string(std::string& out, const std::string& s) {
  out.push_back('"');
  for (unsigned char c : s) {
    switch (c) {
      case '"': out += "\\\""; break;
      case '\\': out += "\\\\"; break;
      case '\b': out += "\\b"; break;
      case '\f': out += "\\f"; break;
      case '\n': out += "\\n"; break;
      case '\r': out += "\\r"; break;
      case '\t': out += "\\t"; break;
      default:
        if (c < 0x20) {
          char buf[8];
          std::snprintf(buf, sizeof(buf), "\\u%04x", c);
          out += buf;
        } else {
          out.push_back(static_cast<char>(c));
        }
        break;
    }
  }
  out.push_back('"');
}

inline void dump_value(std::string& out, const Value& v) {
  if (v.is_null()) {
    out += "null";
  } else if (v.is_bool()) {
    out += v.as_bool() ? "true" : "false";
  } else if (v.is_number()) {
    double d = v.as_double();
    if (!std::isfinite(d)) {
      out += "null";
    } else if (d >= -9007199254740992.0 && d <= 9007199254740992.0 &&
               d == static_cast<double>(static_cast<int64_t>(d))) {
      out += std::to_string(static_cast<int64_t>(d));
    } else {
      char buf[64];
      std::snprintf(buf, sizeof(buf), "%.15g", d);
      out += buf;
    }
  } else if (v.is_string()) {
    dump_string(out, v.as_string());
  } else if (auto arr = v.as_array()) {
    out.push_back('[');
    for (size_t i = 0; i < arr->size(); ++i) {
      if (i > 0) out.push_back(',');
      dump_value(out, (*arr)[i]);
    }
    out.push_back(']');
  } else if (auto obj = v.as_object()) {
    out.push_back('{');
    bool first = true;
    for (const auto& [k, val] : *obj) {
      if (!first) out.push_back(',');
      first = false;
      dump_string(out, k);
      out.push_back(':');
      dump_value(out, val);
    }
    out.push_back('}');
  }
}

}  // namespace detail

inline bool parse(const std::string& src, Value& out) {
  detail::Parser p(src);
  return p.parse(out);
}

inline std::string dump(const Value& v) {
  std::string out;
  detail::dump_value(out, v);
  return out;
}

}  // namespace muziko::json
