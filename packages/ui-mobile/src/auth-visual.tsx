import type { PropsWithChildren, ReactElement } from "react";
import { Platform, Text, View } from "react-native";
import { Circle, Path, Svg } from "react-native-svg";
import { designTokens } from "@routely/design-tokens";
import { useAppearance } from "./appearance";

const { colors, spacing, typography } = designTokens;

const scriptFamily =
  Platform.OS === "ios"
    ? "Snell Roundhand"
    : Platform.OS === "android"
      ? "cursive"
      : '"Segoe Script", "Brush Script MT", cursive';

export function AuthHeading({
  children,
  display = false,
}: PropsWithChildren<{ display?: boolean }>): ReactElement {
  return (
    <Text
      accessibilityRole="header"
      style={{
        color: colors.charcoal,
        fontFamily: scriptFamily,
        fontSize: display ? typography.sizes.display : typography.sizes.welcomeHeading,
        fontWeight: typography.weights.bold,
        lineHeight: display ? typography.lineHeights.display : typography.lineHeights.heading,
      }}
    >
      {children}
    </Text>
  );
}

export function LoginArtwork(): ReactElement {
  const { mode } = useAppearance();
  const accent = designTokens.appearance[mode].primary;
  const foreground = mode === "lime" ? colors.forest : colors.lime;

  return (
    <View
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      pointerEvents="none"
      style={{
        alignSelf: "center",
        aspectRatio: 205 / 170,
        maxWidth: 520,
        width: "100%",
      }}
    >
      <Svg width="100%" height="100%" viewBox="0 0 205 170">
        <Circle cx="-30" cy="15" r="105" fill={accent} />
        <Circle cx="87" cy="38" r="31" fill={foreground} />
        <Circle cx="87" cy="82" r="25" fill={colors.lime} />
        <Circle cx="167" cy="15" r="48" fill={accent} />
        <Circle cx="167" cy="83" r="39" fill={foreground} />
        <Circle cx="15" cy="137" r="34" fill={foreground} />
        <Circle cx="55" cy="135" r="19" fill={colors.lime} />
        <Circle cx="132" cy="127" r="35" fill={accent} />
        <Path d="M130 161 C129 141 143 122 167 121 C165 140 152 158 130 161 Z" fill={foreground} />
        <Path d="M167 121 C188 123 202 138 206 161 C185 160 172 147 167 121 Z" fill={foreground} />
      </Svg>
    </View>
  );
}

export function AuthCornerArtwork(): ReactElement {
  return (
    <View
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      pointerEvents="none"
      style={{
        bottom: 0,
        flexDirection: "row",
        justifyContent: "space-between",
        left: 0,
        position: "absolute",
        right: 0,
      }}
    >
      <Svg width={spacing["3xl"]} height={spacing["3xl"]} viewBox="0 0 64 64">
        <Circle cx="0" cy="64" r="50" fill={colors.forest} />
      </Svg>
      <Svg width={spacing["3xl"]} height={spacing["3xl"]} viewBox="0 0 64 64">
        <Circle cx="64" cy="64" r="50" fill={colors.lime} />
      </Svg>
    </View>
  );
}
