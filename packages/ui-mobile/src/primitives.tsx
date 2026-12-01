import { useState, type PropsWithChildren, type ReactElement } from "react";
import {
  ActivityIndicator,
  Pressable,
  Text,
  TextInput,
  View,
  useWindowDimensions,
  type PressableProps,
  type StyleProp,
  type TextInputProps,
  type TextStyle,
  type ViewStyle,
} from "react-native";
import { designTokens, getFontFamily } from "@routely/design-tokens";
import { RoutelyIcon, type RoutelyIconName } from "./icons";
import { useAppearance } from "./appearance";

const { colors, componentSizes, radius, spacing, typography } = designTokens;

export interface RoutelyButtonProps extends Omit<PressableProps, "children" | "style"> {
  label: string;
  variant?: "primary" | "secondary" | "quiet" | "destructive" | "lime" | "forest";
  trailingIcon?: RoutelyIconName;
  fullWidth?: boolean;
  loading?: boolean;
  disabledAppearance?: "neutral" | "accent";
  style?: StyleProp<ViewStyle>;
}

export function RoutelyButton({
  label,
  variant = "primary",
  trailingIcon,
  fullWidth = false,
  loading = false,
  disabled = false,
  disabledAppearance = "neutral",
  style,
  onBlur,
  onFocus,
  ...pressableProps
}: RoutelyButtonProps): ReactElement {
  const [focused, setFocused] = useState(false);
  const { mode } = useAppearance();
  const appearance = designTokens.appearance[mode];
  const isDisabled = Boolean(disabled || loading);
  const useDisabledAccent = disabled && !loading && disabledAppearance === "accent";
  const isDisabledSecondary = disabled && !loading && !useDisabledAccent && variant === "secondary";
  const isPrimary = variant === "primary";
  const backgroundColor =
    variant === "forest"
      ? colors.forest
      : variant === "primary"
        ? appearance.primary
        : variant === "lime"
          ? colors.lime
          : variant === "secondary"
            ? colors.container
            : "transparent";
  const foregroundColor =
    variant === "forest"
      ? colors.white
      : isPrimary
        ? appearance.onPrimary
        : variant === "lime"
          ? colors.charcoal
          : colors.forest;
  const buttonColor =
    disabled && !loading
      ? useDisabledAccent
        ? variant === "forest"
          ? colors.forest
          : appearance.primary
        : isDisabledSecondary
          ? colors.white
          : colors.container
      : variant === "destructive"
        ? colors.error
        : backgroundColor;
  const buttonForeground =
    disabled && !loading
      ? useDisabledAccent
        ? variant === "forest"
          ? colors.white
          : appearance.onPrimary
        : designTokens.textRoles.secondary
      : variant === "destructive"
        ? colors.white
        : foregroundColor;

  return (
    <Pressable
      accessibilityRole="button"
      accessibilityState={{ busy: loading, disabled: isDisabled }}
      disabled={isDisabled}
      {...pressableProps}
      onBlur={(event) => {
        setFocused(false);
        onBlur?.(event);
      }}
      onFocus={(event) => {
        setFocused(true);
        onFocus?.(event);
      }}
      style={({ pressed }) => [
        {
          alignItems: "center",
          alignSelf: fullWidth ? "stretch" : "flex-start",
          backgroundColor: buttonColor,
          borderColor:
            disabled && !loading
              ? useDisabledAccent
                ? appearance.onPrimary
                : isDisabledSecondary
                  ? designTokens.textRoles.secondary
                  : colors.muted
              : variant === "secondary"
                ? colors.border
                : buttonColor,
          borderStyle: disabled && !loading ? "dashed" : "solid",
          borderRadius:
            variant === "primary" ||
            variant === "destructive" ||
            variant === "lime" ||
            variant === "forest"
              ? radius.pill
              : variant === "secondary"
                ? radius.secondary
                : radius.md,
          borderWidth:
            variant === "secondary" || (disabled && !loading) ? componentSizes.borderWidth : 0,
          minHeight: componentSizes.buttonHeight,
          justifyContent: "center",
          minWidth: componentSizes.touchTarget,
          opacity: pressed && !isDisabled ? 0.88 : 1,
          paddingHorizontal: spacing.lg,
          paddingVertical: spacing.sm,
          transform: [{ scale: pressed && !isDisabled ? 0.99 : 1 }],
        },
        style,
        focused && !isDisabled
          ? { borderColor: buttonForeground, borderStyle: "solid", borderWidth: 2 }
          : null,
      ]}
    >
      <View style={{ alignItems: "center", flexDirection: "row", flexShrink: 1, gap: spacing.sm }}>
        {loading ? <ActivityIndicator color={buttonForeground} size="small" /> : null}
        <Text
          style={{
            color: buttonForeground,
            fontFamily: getFontFamily("semibold"),
            fontSize: typography.sizes.button,
            fontWeight: typography.weights.semibold,
            flexShrink: 1,
            lineHeight: typography.lineHeights.button,
          }}
        >
          {label}
        </Text>
        {trailingIcon && !loading ? (
          <RoutelyIcon
            color={buttonForeground}
            name={trailingIcon}
            size={fullWidth ? componentSizes.icon : componentSizes.iconSmall}
          />
        ) : null}
      </View>
    </Pressable>
  );
}

export interface RoutelySurfaceProps extends PropsWithChildren {
  tone?: "default" | "muted";
  style?: StyleProp<ViewStyle>;
}

export function RoutelySurface({
  children,
  tone = "default",
  style,
}: RoutelySurfaceProps): ReactElement {
  return (
    <View
      style={[
        {
          backgroundColor: tone === "muted" ? colors.container : colors.white,
          borderColor: colors.border,
          borderRadius: radius.card,
          borderWidth: componentSizes.borderWidth,
          padding: spacing.lg,
        },
        style,
      ]}
    >
      {children}
    </View>
  );
}

export interface RoutelyTextFieldProps extends TextInputProps {
  label: string;
  error?: string;
  labelStyle?: StyleProp<TextStyle>;
}

export function RoutelyTextField({
  label,
  error,
  labelStyle,
  style,
  accessibilityHint,
  ...inputProps
}: RoutelyTextFieldProps): ReactElement {
  const borderColor = error ? colors.error : colors.border;

  return (
    <View style={{ gap: spacing.sm }}>
      <Text
        style={[
          {
            color: colors.charcoal,
            fontFamily: getFontFamily("medium"),
            fontSize: typography.sizes.label,
            fontWeight: typography.weights.medium,
          },
          labelStyle,
        ]}
      >
        {label}
      </Text>
      <TextInput
        accessibilityHint={error ?? accessibilityHint}
        accessibilityLabel={label}
        placeholderTextColor={`${colors.charcoal}A6`}
        {...inputProps}
        style={[
          {
            backgroundColor: colors.white,
            borderColor,
            borderRadius: radius.input,
            borderWidth: componentSizes.borderWidth,
            color: colors.forest,
            fontFamily: getFontFamily("regular"),
            fontSize: typography.sizes.label,
            minHeight: componentSizes.buttonHeight,
            paddingHorizontal: spacing.md,
          },
          style,
        ]}
      />
      {error ? (
        <Text
          accessibilityLiveRegion="polite"
          style={{
            color: colors.error,
            fontFamily: getFontFamily("regular"),
            fontSize: typography.sizes.label,
            lineHeight: typography.lineHeights.footnote,
          }}
        >
          {error}
        </Text>
      ) : null}
    </View>
  );
}

export interface PageContainerProps extends PropsWithChildren {
  maxWidth?: number;
  style?: StyleProp<ViewStyle>;
}

export function PageContainer({
  children,
  maxWidth = componentSizes.contentMaxWidth,
  style,
}: PageContainerProps): ReactElement {
  const { width } = useWindowDimensions();
  const horizontalPadding = width >= designTokens.breakpoints.tablet ? spacing.xl : spacing.lg;

  return (
    <View
      style={[
        {
          alignSelf: "center",
          maxWidth,
          paddingHorizontal: horizontalPadding,
          width: "100%",
        },
        style,
      ]}
    >
      {children}
    </View>
  );
}
