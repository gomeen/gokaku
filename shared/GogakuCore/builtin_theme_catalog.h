// 出厂主题目录：主题输出与设置补丁的 ID 校验共用这一份数据。
#ifndef GOGAKU_BUILTIN_THEME_CATALOG_H
#define GOGAKU_BUILTIN_THEME_CATALOG_H

#include <array>
#include <cstdint>
#include <string_view>

namespace gogaku {

// 色位顺序：background, border, text, comment, index, highlight,
// highlightText, highlightComment, cursor, page。
using BuiltinThemeColors = std::array<uint32_t, 10>;
inline constexpr BuiltinThemeColors kGogakuLight{0xffffff, 0xd7dfd9, 0x202925, 0x7d5800, 0x78837d,
                                               0x12996a, 0xffffff, 0xffffff, 0x53655a, 0x7b8880};
inline constexpr BuiltinThemeColors kGogakuDark{0x202823, 0x4b5a50, 0xf2f6f3, 0xe3a82e, 0xa8b3ab,
                                              0x168d64, 0xffffff, 0xffffff, 0xb8c7bc, 0xaab7ae};
inline constexpr BuiltinThemeColors kClaudeLight{0xf5f4f1, 0xdcdad4, 0x1a1918, 0xb0532f, 0x66645f,
                                               0xdf9e87, 0x1a1918, 0x482519, 0xc4613f, 0x66645f};
inline constexpr BuiltinThemeColors kClaudeDark{0x1a1917, 0x34322f, 0xecebe6, 0xf0a585, 0x9a9893,
                                              0xa3523c, 0xffffff, 0xffffff, 0xd77757, 0x9a9893};
inline constexpr BuiltinThemeColors kGrokLight{0xf5f5f5, 0xe5e5e5, 0x1c1c1c, 0x0b6dd3, 0x656565,
                                             0x93bdeb, 0x1c1c1c, 0x102943, 0x1680f3, 0x656565};
inline constexpr BuiltinThemeColors kGrokDark{0x161616, 0x262626, 0xededed, 0x93adff, 0xa9a9a9,
                                            0x28609b, 0xffffff, 0xffffff, 0x4d9bff, 0xa9a9a9};
inline constexpr BuiltinThemeColors kWitchLight{0x15111c, 0x2a2238, 0xe4dcef, 0xc18cff, 0x9d90b3,
                                              0x75bc4c, 0x0f0b15, 0x142a0b, 0x8ef04f, 0x9d90b3};

struct BuiltinThemeSpec {
    const char *id;
    const char *name;
    const BuiltinThemeColors &light;
    const BuiltinThemeColors *dark = nullptr;
    const char *fontCN = "system-ui";
    const char *fontEN = "system-ui";
    int rowHeight = 100;
    int padding = 8;
    int horizontalCandidatePadding = 8;
    int horizontalCandidateGap = 4;
    int horizontalPreeditGap = 4;
};

// Gogaku 保持首位，供旧默认 rime-macos-like 取出厂配色；该别名不是可编辑主题。
inline constexpr BuiltinThemeSpec kBuiltinThemeSpecs[] = {
    {"gogaku", "Gogaku", kGogakuLight, &kGogakuDark},
    {"claude", "Claude", kClaudeLight, &kClaudeDark},
    {"grok", "Grok Bot", kGrokLight, &kGrokDark},
    {"witch", "女巫魔药", kWitchLight},
    {"herdr", "Herdr", kGogakuLight, &kGogakuDark, "PingFangSC-Medium", "JetBrainsMono-Medium", 90, 5, 7, 3, 2},
};

inline bool isBuiltinThemeId(std::string_view id) {
    for (const auto &spec : kBuiltinThemeSpecs) {
        if (spec.id == id) return true;
    }
    return false;
}

}  // namespace gogaku
#endif
