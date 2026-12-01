import { useEffect, useRef, useState, type ReactElement } from "react";
import {
  KeyboardAvoidingView,
  Platform,
  Pressable,
  Text,
  TextInput,
  View,
  type TextInputProps,
} from "react-native";
import { validateSignupDetails, type SignupDetails } from "@routely/auth";
import { designTokens, getFontFamily } from "@routely/design-tokens";
import { AuthCornerArtwork, AuthHeading, RoutelyButton, RoutelyIcon } from "@routely/ui-mobile";
import { FirstLaunchFrame } from "../first-launch/first-launch-frame";

const { colors, componentSizes, radius, spacing, typography } = designTokens;
const emptyDetails: SignupDetails = {
  username: "",
  firstName: "",
  surname: "",
  email: "",
  phone: "",
};

type Step = "details" | "verification" | "password";
type FieldErrors = Partial<Record<keyof SignupDetails, string>>;

interface SignupPreviewScreenProps {
  onExit: () => void;
  onLogin: () => void;
  onDashboardPreview?: () => void;
}

function PreviewField({
  error,
  prefix,
  ...props
}: TextInputProps & { error?: string; prefix?: string }): ReactElement {
  return (
    <View>
      <View
        style={{
          alignItems: "center",
          backgroundColor: colors.background,
          borderColor: error ? colors.error : colors.border,
          borderRadius: radius.pill,
          borderWidth: componentSizes.borderWidth,
          flexDirection: "row",
        }}
      >
        {prefix ? (
          <Text
            style={{
              borderRightColor: colors.border,
              borderRightWidth: componentSizes.borderWidth,
              color: colors.forest,
              fontFamily: getFontFamily("medium"),
              fontSize: typography.sizes.label,
              paddingHorizontal: spacing.md,
            }}
          >
            {prefix}
          </Text>
        ) : null}
        <TextInput
          {...props}
          placeholderTextColor={designTokens.textRoles.secondary}
          style={{
            color: colors.forest,
            flex: 1,
            fontFamily: getFontFamily("regular"),
            fontSize: typography.sizes.label,
            minHeight: componentSizes.welcomeButtonHeight,
            minWidth: 0,
            paddingHorizontal: spacing.md,
            paddingVertical: spacing.sm,
          }}
        />
      </View>
      {error ? (
        <Text
          accessibilityLiveRegion="polite"
          style={{
            color: colors.error,
            fontFamily: getFontFamily("regular"),
            fontSize: typography.sizes.label,
            marginTop: spacing.sm,
          }}
        >
          {error}
        </Text>
      ) : null}
    </View>
  );
}

export function SignupPreviewScreen({
  onExit,
  onLogin,
  onDashboardPreview,
}: SignupPreviewScreenProps): ReactElement {
  const [step, setStep] = useState<Step>("details");
  const [details, setDetails] = useState<SignupDetails>(emptyDetails);
  const [errors, setErrors] = useState<FieldErrors>({});
  const [passwordError, setPasswordError] = useState<string>();
  const password = useRef("");
  const confirmation = useRef("");

  function clearPasswords(): void {
    password.current = "";
    confirmation.current = "";
    setPasswordError(undefined);
  }

  useEffect(
    () => () => {
      password.current = "";
      confirmation.current = "";
    },
    [],
  );

  function goBack(): void {
    clearPasswords();
    if (step === "details") onExit();
    else if (step === "verification") setStep("details");
    else if (step === "password") setStep("verification");
  }

  function updateField(key: keyof SignupDetails, value: string): void {
    setDetails((current) => ({ ...current, [key]: value }));
    setErrors((current) => ({ ...current, [key]: undefined }));
  }

  function continueDetails(): void {
    const result = validateSignupDetails(details);
    if (!result.valid) {
      setErrors(result.errors);
      return;
    }
    setErrors({});
    setStep("verification");
  }

  function continuePassword(): void {
    if (!password.current || !confirmation.current) {
      setPasswordError("Enter and confirm your test password.");
      return;
    }
    if (password.current !== confirmation.current) {
      setPasswordError("Passwords do not match.");
      return;
    }
    if (!onDashboardPreview) {
      setPasswordError("Dashboard preview is not available in this build.");
      return;
    }
    clearPasswords();
    setDetails(emptyDetails);
    onDashboardPreview();
  }

  const heading =
    step === "details"
      ? "Hello...!"
      : step === "verification"
        ? "Check your phone."
        : "Create password.";

  return (
    <KeyboardAvoidingView
      behavior={Platform.OS === "ios" ? "padding" : undefined}
      style={{ flex: 1 }}
    >
      <FirstLaunchFrame maxWidth={520} showHeader={false}>
        <View style={{ flexGrow: 1, paddingBottom: spacing["3xl"] }}>
          <AuthCornerArtwork />
          <Pressable
            accessibilityLabel="Go back"
            accessibilityRole="button"
            onPress={goBack}
            style={{
              alignItems: "flex-start",
              justifyContent: "center",
              minHeight: componentSizes.touchTarget,
              minWidth: componentSizes.touchTarget,
            }}
          >
            <RoutelyIcon name="arrowLeft" />
          </Pressable>
          <View style={{ flexGrow: 1, paddingTop: spacing.xl }}>
            <AuthHeading display>{heading}</AuthHeading>
            {step === "details" ? (
              <>
                <View style={{ gap: spacing.md, marginTop: spacing["2xl"] }}>
                  <PreviewField
                    accessibilityLabel="Username"
                    autoCapitalize="none"
                    autoCorrect={false}
                    error={errors.username}
                    onChangeText={(value) => updateField("username", value)}
                    placeholder="Username"
                    value={details.username}
                  />
                  <PreviewField
                    accessibilityLabel="First name"
                    error={errors.firstName}
                    onChangeText={(value) => updateField("firstName", value)}
                    placeholder="First name"
                    value={details.firstName}
                  />
                  <PreviewField
                    accessibilityLabel="Surname"
                    error={errors.surname}
                    onChangeText={(value) => updateField("surname", value)}
                    placeholder="Surname"
                    value={details.surname}
                  />
                  <PreviewField
                    accessibilityLabel="Email address"
                    autoCapitalize="none"
                    autoCorrect={false}
                    error={errors.email}
                    keyboardType="email-address"
                    onChangeText={(value) => updateField("email", value)}
                    placeholder="Email address"
                    value={details.email}
                  />
                  <PreviewField
                    accessibilityHint="Use a Nigerian number or include an international country code."
                    accessibilityLabel="Phone number"
                    error={errors.phone}
                    keyboardType="phone-pad"
                    onChangeText={(value) => updateField("phone", value)}
                    placeholder="Phone number"
                    prefix={details.phone.trim().startsWith("+") ? undefined : "+234"}
                    value={details.phone}
                  />
                </View>
                <RoutelyButton
                  label="Sign up"
                  onPress={continueDetails}
                  style={{
                    alignSelf: "center",
                    marginTop: spacing.xl,
                    minHeight: componentSizes.welcomeButtonHeight,
                    minWidth: spacing["3xl"] * 2 + spacing.xl,
                  }}
                />
                <Text
                  style={{
                    color: designTokens.textRoles.secondary,
                    fontFamily: getFontFamily("regular"),
                    fontSize: typography.sizes.label,
                    marginTop: spacing.sm,
                    textAlign: "center",
                  }}
                >
                  Preview only. Use test details; nothing is sent or saved.
                </Text>
              </>
            ) : null}
            {step === "verification" ? (
              <>
                <Text
                  style={{
                    color: designTokens.textRoles.secondary,
                    fontFamily: getFontFamily("regular"),
                    lineHeight: typography.lineHeights.body,
                    marginTop: spacing.lg,
                  }}
                >
                  Preview only. No SMS was sent and your phone has not been verified.
                </Text>
                <View style={{ marginTop: spacing.xl }}>
                  <PreviewField
                    accessibilityLabel="Example verification code"
                    autoComplete="off"
                    keyboardType="number-pad"
                    maxLength={6}
                    placeholder="Example code"
                  />
                </View>
                <RoutelyButton
                  label="Continue preview"
                  onPress={() => setStep("password")}
                  style={{ alignSelf: "center", marginTop: spacing.xl }}
                />
              </>
            ) : null}
            {step === "password" ? (
              <>
                <Text
                  style={{
                    color: designTokens.textRoles.secondary,
                    fontFamily: getFontFamily("regular"),
                    lineHeight: typography.lineHeights.body,
                    marginTop: spacing.lg,
                  }}
                >
                  Preview only. Use a test password; continuing opens a sample dashboard, not an
                  account.
                </Text>
                <View style={{ gap: spacing.md, marginTop: spacing.xl }}>
                  <PreviewField
                    accessibilityLabel="Password"
                    autoCapitalize="none"
                    autoComplete="off"
                    onChangeText={(value) => {
                      password.current = value;
                      setPasswordError(undefined);
                    }}
                    placeholder="Password"
                    secureTextEntry
                  />
                  <PreviewField
                    accessibilityLabel="Confirm password"
                    autoCapitalize="none"
                    autoComplete="off"
                    error={passwordError}
                    onChangeText={(value) => {
                      confirmation.current = value;
                      setPasswordError(undefined);
                    }}
                    placeholder="Confirm password"
                    secureTextEntry
                  />
                </View>
                <RoutelyButton
                  label="Continue"
                  onPress={continuePassword}
                  style={{ alignSelf: "center", marginTop: spacing.xl }}
                />
              </>
            ) : null}
          </View>
          {step === "details" ? (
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
          ) : null}
        </View>
      </FirstLaunchFrame>
    </KeyboardAvoidingView>
  );
}
