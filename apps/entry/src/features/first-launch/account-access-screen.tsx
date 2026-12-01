import type { ReactElement } from "react";
import { Pressable, Text, View } from "react-native";
import { designTokens, getFontFamily } from "@routely/design-tokens";
import { AuthCornerArtwork, AuthHeading, RoutelyButton, RoutelyIcon } from "@routely/ui-mobile";
import type { PublicExperience } from "./experience";
import { experienceDetails } from "./experience";
import { FirstLaunchFrame } from "./first-launch-frame";

const { colors, componentSizes, spacing, typography } = designTokens;

interface AccountAccessScreenProps {
  experience: PublicExperience;
  message?: string;
  canCreateAccount: boolean;
  onBack: () => void;
  onSwitch: () => void;
  onLogin: () => void;
  onCreateAccount: () => void;
}

export function AccountAccessScreen({
  experience,
  message,
  canCreateAccount,
  onBack,
  onSwitch,
  onLogin,
  onCreateAccount,
}: AccountAccessScreenProps): ReactElement {
  const description =
    !canCreateAccount && experience !== "agent"
      ? "Phone verification is not configured in this build. No account or role access is created."
      : experience === "agent"
      ? "Agent access is provisioned by Routely operations. Choosing this experience does not grant staff access."
      : experience === "customer"
        ? "Create or access your Routely identity with a verified phone number."
        : `A Routely identity can be used for ${experienceDetails[experience].title.toLowerCase()} access. Role membership and approval are checked separately.`;

  return (
    <FirstLaunchFrame maxWidth={520} showHeader={false}>
      <View style={{ flex: 1, paddingBottom: spacing["3xl"] }}>
        <AuthCornerArtwork />
        <Pressable
          accessibilityLabel="Go back"
          accessibilityRole="button"
          onPress={onBack}
          style={{
            alignItems: "flex-start",
            justifyContent: "center",
            minHeight: componentSizes.touchTarget,
            minWidth: componentSizes.touchTarget,
          }}
        >
          <RoutelyIcon name="arrowLeft" />
        </Pressable>
        <View style={{ flex: 1, paddingTop: spacing.xl }}>
          <AuthHeading>Hello...!</AuthHeading>
          <Text
            style={{
              color: designTokens.textRoles.secondary,
              fontFamily: getFontFamily("regular"),
              fontSize: typography.sizes.body,
              lineHeight: typography.lineHeights.body,
              marginTop: spacing.sm,
            }}
          >
            {description}
          </Text>
          {message ? (
            <Text
              accessibilityLiveRegion="polite"
              style={{
                color: colors.error,
                fontFamily: getFontFamily("medium"),
                fontSize: typography.sizes.label,
                lineHeight: typography.lineHeights.supporting,
                marginTop: spacing.md,
                textAlign: "center",
              }}
            >
              {message}
            </Text>
          ) : null}
          <RoutelyButton
            disabled={!canCreateAccount}
            fullWidth
            label={experience === "agent" ? "Operations-provisioned access" : "Continue with phone"}
            onPress={onCreateAccount}
            style={{ marginTop: spacing.xl }}
            variant="forest"
          />
        </View>
        <Pressable
          accessibilityRole="button"
          onPress={onLogin}
          style={{
            alignItems: "center",
            justifyContent: "center",
            minHeight: componentSizes.touchTarget,
          }}
        >
          <Text
            style={{
              color: colors.forest,
              fontFamily: getFontFamily("medium"),
              fontSize: typography.sizes.label,
            }}
          >
            Already have an account?{" "}
            <Text style={{ color: colors.charcoal, fontFamily: getFontFamily("semibold") }}>
              Log in
            </Text>
          </Text>
        </Pressable>
        <RoutelyButton
          fullWidth
          label="Switch experience"
          onPress={onSwitch}
          style={{ marginTop: spacing.sm }}
          variant="quiet"
        />
      </View>
    </FirstLaunchFrame>
  );
}
