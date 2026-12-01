import { useEffect, useRef, useState, type KeyboardEvent, type ReactElement } from "react";
import { AccessibilityInfo, Animated, Platform, Pressable, Text, View } from "react-native";
import { designTokens, getFontFamily } from "@routely/design-tokens";
import { RoutelyIcon, type RoutelyIconName } from "./icons";
import { useAppearance } from "./appearance";

const { colors, componentSizes, radius, spacing, typography } = designTokens;

export interface RoleSelectionItemProps {
  label: string;
  description: string;
  icon: RoutelyIconName;
  selected: boolean;
  surfaceTone: "lime" | "white";
  compact?: boolean;
  onSelect: () => void;
}

export function SelectionIndicator({
  selected,
  onDark = false,
}: {
  selected: boolean;
  onDark?: boolean;
}): ReactElement {
  return (
    <View
      accessibilityLabel={selected ? "Selected" : undefined}
      style={{
        alignItems: "center",
        borderColor: onDark ? colors.white : colors.forest,
        borderRadius: radius.pill,
        borderWidth: selected ? 2 : componentSizes.borderWidth,
        height: 24,
        justifyContent: "center",
        width: 24,
      }}
    >
      {selected ? (
        <View
          style={{
            backgroundColor: onDark ? colors.white : colors.forest,
            borderRadius: radius.pill,
            height: 12,
            width: 12,
          }}
        />
      ) : null}
    </View>
  );
}

export function RoleSelectionItem({
  label,
  description,
  icon,
  selected,
  surfaceTone,
  compact = false,
  onSelect,
}: RoleSelectionItemProps): ReactElement {
  const [focused, setFocused] = useState(false);
  const [reduceMotion, setReduceMotion] = useState(true);
  const scale = useRef(new Animated.Value(1)).current;
  const previouslySelected = useRef(selected);
  const { mode } = useAppearance();
  const accentSurface = surfaceTone === "lime";
  const onDark = accentSurface && mode === "emerald";
  const backgroundColor = accentSurface ? designTokens.appearance[mode].primary : colors.white;

  useEffect(() => {
    let active = true;
    let preferenceChanged = false;
    const subscription = AccessibilityInfo.addEventListener("reduceMotionChanged", (enabled) => {
      preferenceChanged = true;
      setReduceMotion(enabled);
    });
    void AccessibilityInfo.isReduceMotionEnabled()
      .then((enabled) => {
        if (active && !preferenceChanged) setReduceMotion(enabled);
      })
      .catch(() => {
        console.warn("Could not read the reduced-motion preference.");
      });
    return () => {
      active = false;
      subscription.remove();
    };
  }, []);

  useEffect(() => {
    const newlySelected = selected && !previouslySelected.current;
    previouslySelected.current = selected;
    scale.setValue(1);
    if (!newlySelected || reduceMotion) return;

    const animation = Animated.sequence([
      Animated.timing(scale, {
        toValue: 1.012,
        duration: designTokens.motion.fast,
        useNativeDriver: Platform.OS !== "web",
      }),
      Animated.timing(scale, {
        toValue: 1,
        duration: designTokens.motion.fast,
        useNativeDriver: Platform.OS !== "web",
      }),
    ]);
    animation.start();
    return () => {
      animation.stop();
      scale.setValue(1);
    };
  }, [reduceMotion, scale, selected]);
  const keyboardProps =
    Platform.OS === "web"
      ? {
          onKeyDown: (event: KeyboardEvent<HTMLDivElement>) => {
            if (event.key === " " || event.key === "Enter") {
              event.preventDefault();
              onSelect();
            }
          },
        }
      : {};

  return (
    <Animated.View style={{ transform: [{ scale }] }}>
      <Pressable
        {...keyboardProps}
        aria-checked={Platform.OS === "web" ? selected : undefined}
        accessibilityLabel={`${label}. ${description}`}
        accessibilityRole="radio"
        accessibilityState={{ checked: selected, selected }}
        onBlur={() => setFocused(false)}
        onFocus={() => setFocused(true)}
        onPress={onSelect}
        style={({ pressed }) => ({
          alignItems: "center",
          backgroundColor,
          borderColor: focused
            ? onDark
              ? colors.white
              : colors.forest
            : selected
              ? onDark
                ? colors.lime
                : colors.forest
              : accentSurface
                ? backgroundColor
                : colors.border,
          borderStyle: focused ? "dashed" : "solid",
          borderRadius: radius.card,
          borderWidth: 2,
          flexDirection: "row",
          minHeight: compact ? 76 : 80,
          opacity: pressed ? 0.86 : 1,
          paddingHorizontal: compact ? spacing.sm + spacing.xs : spacing.md,
          paddingVertical: spacing.sm,
          shadowColor: designTokens.shadows.card.shadowColor,
          shadowOffset: { width: 0, height: 4 },
          shadowOpacity: selected ? 0.07 : 0.04,
          shadowRadius: 16,
          elevation: 1,
        })}
      >
        <View
          style={{
            alignItems: "center",
            backgroundColor: accentSurface ? colors.white : colors.container,
            borderColor: colors.border,
            borderRadius: radius.lg,
            borderWidth: componentSizes.borderWidth,
            height: compact ? 44 : 48,
            justifyContent: "center",
            width: compact ? 44 : 48,
          }}
        >
          <RoutelyIcon color={colors.forest} name={icon} size={componentSizes.iconLarge} />
        </View>
        <View
          style={{
            flex: 1,
            marginLeft: compact ? spacing.sm + spacing.xs : spacing.md,
            minWidth: 0,
          }}
        >
          <Text
            style={{
              color: onDark ? colors.white : colors.charcoal,
              fontFamily: getFontFamily("semibold"),
              fontSize: typography.sizes.label,
              lineHeight: typography.lineHeights.footnote,
            }}
          >
            {label}
          </Text>
          <Text
            style={{
              color: onDark ? colors.white : designTokens.textRoles.secondary,
              fontFamily: getFontFamily("regular"),
              fontSize: typography.sizes.caption,
              lineHeight: typography.lineHeights.footnote,
              marginTop: spacing.xs,
            }}
          >
            {description}
          </Text>
        </View>
        <View style={{ alignItems: "center", marginLeft: spacing.sm }}>
          <SelectionIndicator selected={selected} onDark={onDark} />
        </View>
      </Pressable>
    </Animated.View>
  );
}
