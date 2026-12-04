// 内置主题契约：两端从同一份出厂目录取调色板与排版。
// 形状见 theme_contract.h；锚点色由 tests/theme_contract_test.cpp 冻结。
#include "include/gogaku_core.h"
#include "builtin_theme_catalog.h"

#include "../third_party/json.hpp"

#include <cstdlib>
#include <cstring>
#include <string>

namespace {

using Json = nlohmann::json;

Json palette(const gogaku::BuiltinThemeColors &values, const gogaku::BuiltinThemeSpec &spec) {
    static constexpr std::array keys = {"background", "border", "text", "comment", "index",
                                        "highlight", "highlightText", "highlightComment", "cursor", "page"};
    static_assert(keys.size() == gogaku::BuiltinThemeColors{}.size());
    Json p = Json::object();
    for (size_t i = 0; i < keys.size(); ++i) p[keys[i]] = values[i];
    p["visual"] = {{"radius", 8}, {"padding", spec.padding}, {"rowHeight", spec.rowHeight},
                   {"opacity", 100}, {"bgOpacity", 100}, {"imageOpacity", 25}};
    if (spec.horizontalCandidatePadding != 8) p["visual"]["horizontalCandidatePadding"] = spec.horizontalCandidatePadding;
    if (spec.horizontalCandidateGap != 4) p["visual"]["horizontalCandidateGap"] = spec.horizontalCandidateGap;
    if (spec.horizontalPreeditGap != 4) p["visual"]["horizontalPreeditGap"] = spec.horizontalPreeditGap;
    return p;
}

Json theme(const gogaku::BuiltinThemeSpec &spec) {
    Json t = {{"id", spec.id}, {"name", spec.name}, {"light", palette(spec.light, spec)},
              {"typography", {{"fontCN", spec.fontCN}, {"fontEN", spec.fontEN},
                              {"fontSize", 14}, {"indexSize", 11}}}};
    if (spec.dark) t["dark"] = palette(*spec.dark, spec);
    return t;
}

// gc_themes_builtin 与 gc_themes_effective 共用同一份出厂 JSON。
const Json &builtinThemes() {
    static const Json themes = [] {
        Json list = Json::array();
        for (const auto &spec : gogaku::kBuiltinThemeSpecs) list.push_back(theme(spec));
        return list;
    }();
    return themes;
}

// 输出统一走这里：库内分配、NUL 结尾、长度与 strlen 一致。
int32_t emit(const Json &value, char **out, size_t *out_len) {
    const std::string text = value.dump();
    char *buffer = static_cast<char *>(std::malloc(text.size() + 1));
    if (!buffer) return 4;
    std::memcpy(buffer, text.data(), text.size());
    buffer[text.size()] = '\0';
    *out = buffer;
    *out_len = text.size();
    return 0;
}

// RFC 7386 求差：把 base（出厂）变成 edited（草稿）的最小补丁。
// changed 表示补丁非空；空对象即「与出厂一致」。
Json mergePatch(const Json &base, const Json &edited, bool &changed) {
    if (!base.is_object() || !edited.is_object()) {
        changed = !(base == edited);
        return edited;
    }
    Json patch = Json::object();
    bool any = false;
    for (auto it = base.begin(); it != base.end(); ++it) {
        if (!edited.contains(it.key())) {
            patch[it.key()] = nullptr;
            any = true;
        }
    }
    for (auto it = edited.begin(); it != edited.end(); ++it) {
        const auto found = base.find(it.key());
        if (found == base.end()) {
            patch[it.key()] = it.value();
            any = true;
            continue;
        }
        bool child = false;
        Json nested = mergePatch(*found, it.value(), child);
        if (child) {
            patch[it.key()] = nested;
            any = true;
        }
    }
    changed = any;
    return patch;
}

}  // namespace

extern "C" int32_t gc_themes_builtin(char **out, size_t *out_len) {
    if (!out || !out_len) return 1;
    *out = nullptr;
    *out_len = 0;
    try {
        return emit(builtinThemes(), out, out_len);
    } catch (...) {
        if (out) *out = nullptr;
        if (out_len) *out_len = 0;
        return 5;
    }
}

extern "C" int32_t gc_themes_effective(const char *overrides, size_t len, char **out,
                                         size_t *out_len) {
    if (!out || !out_len || (!overrides && len != 0)) return 1;
    *out = nullptr;
    *out_len = 0;
    try {
        Json patch = Json::object();
        if (overrides && len) {
            patch = Json::parse(overrides, overrides + len, nullptr, false);
            if (patch.is_discarded() || !patch.is_object()) return 2;
        }
        Json themes = builtinThemes();
        for (auto &entry : themes) {
            const std::string id = entry.value("id", std::string());
            const auto found = patch.find(id);
            if (found != patch.end() && found->is_object()) {
                Json value = *found;
                value.erase("id");  // 补丁不得改主题身份
                entry.merge_patch(value);
            }
            entry["id"] = id;
        }
        return emit(themes, out, out_len);
    } catch (...) {
        if (out) *out = nullptr;
        if (out_len) *out_len = 0;
        return 5;
    }
}

extern "C" int32_t gc_theme_override_make(const char *builtin_id, const char *edited,
                                            size_t edited_len, char **out, size_t *out_len) {
    if (!builtin_id || !edited || !out || !out_len) return 1;
    *out = nullptr;
    *out_len = 0;
    try {
        const Json &factory = builtinThemes();
        const Json *base = nullptr;
        for (const auto &entry : factory) {
            if (entry.value("id", std::string()) == builtin_id) {
                base = &entry;
                break;
            }
        }
        if (!base) return 1;
        Json value = Json::parse(edited, edited + edited_len, nullptr, false);
        if (value.is_discarded() || !value.is_object()) return 2;
        // 两边都剥除 id：主题身份不参与求差，补丁也不能改它。
        value.erase("id");
        Json origin = *base;
        origin.erase("id");
        bool changed = false;
        const Json patch = mergePatch(origin, value, changed);
        return emit(patch, out, out_len);
    } catch (...) {
        if (out) *out = nullptr;
        if (out_len) *out_len = 0;
        return 5;
    }
}

