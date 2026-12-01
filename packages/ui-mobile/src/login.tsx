import { useRef, useState, type ReactElement } from "react";
import {
  KeyboardAvoidingView,
  Modal,
  Platform,
  Pressable,
  ScrollView,
  Text,
  TextInput,
  View,
} from "react-native";
import { SafeAreaView } from "react-native-safe-area-context";
import { designTokens, getFontFamily } from "@routely/design-tokens";
import { AuthHeading, LoginArtwork } from "./auth-visual";
import { RoutelyIcon } from "./icons";
import { PageContainer, RoutelyButton, RoutelyTextField } from "./primitives";

const { colors, componentSizes, radius, spacing, typography } = designTokens;

export interface LoginCountry {
  country: string;
  name: string;
  callingCode: string;
}

export interface LoginScreenProps {
  countries: readonly LoginCountry[];
  onBack: () => void;
  onCreateAccount?: () => void;
  onLogin: (
    identity: { phone: string; country: string } | { email: string },
    password: string,
  ) => Promise<void>;
  onRecovery: (method: "phone" | "email", value: string, country: string) => Promise<string>;
  onPreviewLogin?: () => Promise<void>;
  passwordSignInAvailable?: boolean;
  recoveryAvailable?: boolean;
  previewOnly?: boolean;
}

type Sheet = "recovery" | "countries" | null;

const labelStyle = {
  color: colors.charcoal,
  fontFamily: getFontFamily("medium"),
  fontSize: typography.sizes.label,
  fontWeight: typography.weights.medium,
} as const;

const fieldLabelStyle = {
  ...labelStyle,
  fontFamily: getFontFamily("semibold"),
  fontWeight: typography.weights.semibold,
} as const;

export function LoginScreen({
  countries,
  onBack,
  onCreateAccount,
  onLogin,
  onRecovery,
  onPreviewLogin,
  passwordSignInAvailable = true,
  recoveryAvailable = true,
  previewOnly = false,
}: LoginScreenProps): ReactElement {
  const [country, setCountry] = useState<LoginCountry>(countries[0]!);
  const [sheet, setSheet] = useState<Sheet>(null);
  const [recoveryMethod, setRecoveryMethod] = useState<"phone" | "email">("phone");
  const [showPassword, setShowPassword] = useState(false);
  const [hasPassword, setHasPassword] = useState(false);
  const [pending, setPending] = useState(false);
  const [message, setMessage] = useState<string | null>(null);
  const [notice, setNotice] = useState(false);
  const previewActive = previewOnly && onPreviewLogin !== undefined;
  const passwordUnavailable = !passwordSignInAvailable && !previewActive;
  const identity = useRef("");
  const password = useRef("");
  const recovery = useRef("");
  const busy = useRef(false);

  function show(next: Sheet): void {
    setMessage(null);
    setNotice(false);
    setSheet(next);
  }

  async function run(action: () => Promise<void>): Promise<void> {
    if (busy.current) return;
    busy.current = true;
    setPending(true);
    setMessage(null);
    setNotice(false);
    try {
      await action();
    } catch (error) {
      setMessage(
        error instanceof Error ? error.message : "Something went wrong. Please try again.",
      );
    } finally {
      busy.current = false;
      setPending(false);
    }
  }

  function openRecovery(): void {
    setRecoveryMethod(identity.current.includes("@") ? "email" : "phone");
    recovery.current = "";
    show("recovery");
  }

  function passwordField(): ReactElement {
    return (
      <View style={{ marginTop: spacing.lg }}>
        <View
          style={{
            alignItems: "center",
            backgroundColor: colors.background,
            borderColor: colors.border,
            borderRadius: radius.pill,
            borderWidth: componentSizes.borderWidth,
            flexDirection: "row",
          }}
        >
          <TextInput
            accessibilityLabel="Password"
            autoCapitalize="none"
            autoComplete="current-password"
            onChangeText={(value) => {
              password.current = value;
              setHasPassword(value.length > 0);
            }}
            placeholder="••••••••••••"
            placeholderTextColor={colors.forest}
            secureTextEntry={!showPassword}
            style={{
              color: colors.forest,
              flex: 1,
              fontFamily: getFontFamily("regular"),
              fontSize: hasPassword ? typography.sizes.label : typography.sizes.sectionHeading,
              lineHeight: typography.lineHeights.body,
              minHeight: componentSizes.welcomeButtonHeight,
              minWidth: 0,
              paddingHorizontal: spacing.md,
              paddingVertical: spacing.sm,
            }}
          />
          <Pressable
            accessibilityLabel={showPassword ? "Hide password" : "Show password"}
            accessibilityRole="button"
            onPress={() => setShowPassword(!showPassword)}
            style={{
              alignItems: "center",
              justifyContent: "center",
              minHeight: componentSizes.touchTarget,
              minWidth: componentSizes.touchTarget,
            }}
          >
            <RoutelyIcon name="eye" />
          </Pressable>
        </View>
      </View>
    );
  }

  function signIn(): void {
    void run(async () => {
      if (previewActive && onPreviewLogin) {
        password.current = "";
        await onPreviewLogin();
        return;
      }
      const value = identity.current.trim();
      const loginIdentity = value.includes("@")
        ? { email: value }
        : { phone: value, country: countries[0]!.country };
      await onLogin(loginIdentity, password.current);
      password.current = "";
    });
  }

  function errorMessage(): ReactElement | null {
    return message ? (
      <Text
        accessibilityLiveRegion="polite"
        style={{
          color: notice ? colors.forest : colors.error,
          fontFamily: getFontFamily("medium"),
          lineHeight: typography.lineHeights.supporting,
          marginTop: spacing.md,
        }}
      >
        {message}
      </Text>
    ) : null;
  }

  function forgot(): ReactElement {
    return (
      <Pressable
        accessibilityRole="button"
        onPress={openRecovery}
        style={{
          alignSelf: "flex-end",
          justifyContent: "center",
          minHeight: componentSizes.touchTarget,
        }}
      >
        <Text style={{ ...labelStyle, color: colors.forest }}>Forgot password?</Text>
      </Pressable>
    );
  }

  return (
    <SafeAreaView edges={["top", "bottom"]} style={{ backgroundColor: colors.white, flex: 1 }}>
      <KeyboardAvoidingView
        behavior={Platform.OS === "ios" ? "padding" : undefined}
        style={{ flex: 1 }}
      >
        <ScrollView contentContainerStyle={{ flexGrow: 1 }} keyboardShouldPersistTaps="handled">
          <View style={{ alignSelf: "center", maxWidth: 520, width: "100%" }}>
            <LoginArtwork />
            <View style={{ left: spacing.md, position: "absolute", top: spacing.sm }}>
              <Pressable
                accessibilityLabel="Go back"
                accessibilityRole="button"
                onPress={onBack}
                style={{
                  alignItems: "center",
                  backgroundColor: colors.white,
                  borderRadius: radius.pill,
                  justifyContent: "center",
                  minHeight: componentSizes.touchTarget,
                  minWidth: componentSizes.touchTarget,
                }}
              >
                <RoutelyIcon name="arrowLeft" />
              </Pressable>
            </View>
          </View>
          <PageContainer maxWidth={520} style={{ flexGrow: 1, paddingBottom: spacing.lg }}>
            <View style={{ flexGrow: 1 }}>
              <View style={{ marginTop: spacing.xl + spacing.sm }}>
                <AuthHeading display>{"Welcome\nBack"}</AuthHeading>
              </View>
              {previewOnly ? (
                <Text
                  style={{
                    color: designTokens.textRoles.secondary,
                    fontFamily: getFontFamily("regular"),
                    fontSize: typography.sizes.label,
                    marginTop: spacing.sm,
                  }}
                >
                  Demo only. No real sign-in.
                </Text>
              ) : null}
              <View style={{ marginTop: spacing["2xl"] }}>
                <View
                  style={{
                    alignItems: "center",
                    backgroundColor: colors.background,
                    borderColor: colors.border,
                    borderRadius: radius.pill,
                    borderWidth: componentSizes.borderWidth,
                    flexDirection: "row",
                  }}
                >
                  <TextInput
                    accessibilityLabel="Phone number or email"
                    accessibilityHint={`For numbers outside ${countries[0]!.name}, include the international country code.`}
                    autoCapitalize="none"
                    autoComplete="username"
                    autoCorrect={false}
                    onChangeText={(value) => {
                      identity.current = value;
                    }}
                    placeholder="Phone or email (+ country code)"
                    placeholderTextColor={`${colors.charcoal}A6`}
                    style={{
                      color: colors.forest,
                      flex: 1,
                      fontFamily: getFontFamily("regular"),
                      fontSize: typography.sizes.label,
                      lineHeight: typography.lineHeights.body,
                      minHeight: componentSizes.welcomeButtonHeight,
                      minWidth: 0,
                      paddingHorizontal: spacing.md,
                      paddingVertical: spacing.sm,
                    }}
                  />
                </View>
                {passwordField()}
                {!previewOnly ? forgot() : null}
                {!sheet ? errorMessage() : null}
                <RoutelyButton
                  disabled={pending || passwordUnavailable}
                  disabledAppearance="accent"
                  label={pending ? "Please wait..." : previewActive ? "Test log in" : "Log in"}
                  onPress={signIn}
                  style={{
                    alignSelf: "center",
                    borderWidth: 0,
                    marginTop: spacing.md,
                    minHeight: componentSizes.welcomeButtonHeight,
                    minWidth: spacing["3xl"] * 2 + spacing.xl,
                  }}
                  variant="primary"
                />
                {passwordUnavailable ? (
                  <Text
                    accessibilityLiveRegion="polite"
                    style={{
                      color: designTokens.textRoles.secondary,
                      fontFamily: getFontFamily("regular"),
                      fontSize: typography.sizes.label,
                      marginTop: spacing.sm,
                      textAlign: "center",
                    }}
                  >
                    Sign-in is not configured.
                  </Text>
                ) : null}
              </View>
              {onCreateAccount ? (
                <Pressable
                  accessibilityRole="button"
                  disabled={pending}
                  onPress={onCreateAccount}
                  style={{
                    alignItems: "center",
                    justifyContent: "center",
                    marginTop: "auto",
                    minHeight: componentSizes.touchTarget,
                    paddingTop: spacing.sm,
                  }}
                >
                  <Text style={{ ...labelStyle, color: colors.forest }}>
                    New user?{" "}
                    <Text style={{ ...fieldLabelStyle, color: colors.charcoal }}>Sign up</Text>
                  </Text>
                </Pressable>
              ) : null}
            </View>
          </PageContainer>
        </ScrollView>
        <Modal
          animationType="slide"
          onRequestClose={() => show(null)}
          transparent
          visible={sheet !== null}
        >
          <KeyboardAvoidingView
            behavior={Platform.OS === "ios" ? "padding" : undefined}
            style={{
              backgroundColor: `${colors.charcoal}66`,
              flex: 1,
              justifyContent: "center",
              padding: spacing.lg,
            }}
          >
            <View
              accessibilityViewIsModal
              style={{
                alignSelf: "center",
                backgroundColor: colors.white,
                borderRadius: radius.panel,
                maxHeight: "90%",
                maxWidth: 480,
                padding: spacing.lg,
                width: "100%",
              }}
            >
              <ScrollView keyboardShouldPersistTaps="handled">
                <View
                  style={{
                    alignItems: "center",
                    flexDirection: "row",
                    justifyContent: "space-between",
                  }}
                >
                  {sheet === "countries" ? (
                    <Pressable
                      accessibilityRole="button"
                      onPress={() => show("recovery")}
                      style={{ minHeight: componentSizes.touchTarget, justifyContent: "center" }}
                    >
                      <Text style={{ ...labelStyle, color: colors.forest }}>Back</Text>
                    </Pressable>
                  ) : (
                    <View />
                  )}
                  <Pressable
                    accessibilityLabel="Close recovery"
                    accessibilityRole="button"
                    onPress={() => show(null)}
                    style={{ minHeight: componentSizes.touchTarget, justifyContent: "center" }}
                  >
                    <Text style={labelStyle}>Close</Text>
                  </Pressable>
                </View>
                {sheet === "countries" ? (
                  <>
                    <Text
                      accessibilityRole="header"
                      style={{ ...labelStyle, fontSize: typography.sizes.sectionHeading }}
                    >
                      Select country
                    </Text>
                    {countries.map((option) => (
                      <Pressable
                        accessibilityRole="button"
                        accessibilityState={{ selected: option.country === country.country }}
                        key={option.country}
                        onPress={() => {
                          setCountry(option);
                          show("recovery");
                        }}
                        style={{
                          flexDirection: "row",
                          justifyContent: "space-between",
                          minHeight: componentSizes.buttonHeight,
                          paddingTop: spacing.md,
                        }}
                      >
                        <Text style={labelStyle}>{option.name}</Text>
                        <Text style={labelStyle}>{option.callingCode}</Text>
                      </Pressable>
                    ))}
                  </>
                ) : null}
                {sheet === "recovery" ? (
                  <>
                    <Text
                      accessibilityRole="header"
                      style={{ ...labelStyle, fontSize: typography.sizes.sectionHeading }}
                    >
                      Reset your password
                    </Text>
                    <Text
                      style={{
                        color: designTokens.textRoles.secondary,
                        fontFamily: getFontFamily("regular"),
                        lineHeight: typography.lineHeights.body,
                        marginVertical: spacing.md,
                      }}
                    >
                      {recoveryAvailable
                        ? "Choose a verified contact method for recovery."
                        : "Password recovery is not configured yet. Contact support."}
                    </Text>
                    {recoveryAvailable ? (
                      <>
                        <View
                          style={{
                            flexDirection: "row",
                            gap: spacing.sm,
                            marginBottom: spacing.md,
                          }}
                        >
                          <RoutelyButton
                            label="Phone"
                            onPress={() => {
                              recovery.current = "";
                              setMessage(null);
                              setRecoveryMethod("phone");
                            }}
                            variant="secondary"
                          />
                          <RoutelyButton
                            label="Email"
                            onPress={() => {
                              recovery.current = "";
                              setMessage(null);
                              setRecoveryMethod("email");
                            }}
                            variant="secondary"
                          />
                        </View>
                        {recoveryMethod === "phone" ? (
                          <Pressable
                            accessibilityLabel={`Country code ${country.name} ${country.callingCode}`}
                            accessibilityRole="button"
                            onPress={() => show("countries")}
                            style={{
                              justifyContent: "center",
                              minHeight: componentSizes.touchTarget,
                            }}
                          >
                            <Text style={{ ...labelStyle, color: colors.forest }}>
                              {country.name} {country.callingCode}
                            </Text>
                          </Pressable>
                        ) : null}
                        <RoutelyTextField
                          key={recoveryMethod}
                          label={
                            recoveryMethod === "email"
                              ? "Email address"
                              : `Phone number (${country.callingCode})`
                          }
                          autoCapitalize="none"
                          keyboardType={recoveryMethod === "email" ? "email-address" : "phone-pad"}
                          onChangeText={(value) => {
                            recovery.current = value;
                          }}
                        />
                        {errorMessage()}
                        <View style={{ marginTop: spacing.lg }}>
                          <RoutelyButton
                            disabled={pending}
                            fullWidth
                            label={pending ? "Please wait..." : "Continue"}
                            onPress={() =>
                              void run(async () => {
                                const result = await onRecovery(
                                  recoveryMethod,
                                  recovery.current.trim(),
                                  country.country,
                                );
                                setMessage(result);
                                setNotice(true);
                              })
                            }
                          />
                        </View>
                      </>
                    ) : null}
                  </>
                ) : null}
              </ScrollView>
            </View>
          </KeyboardAvoidingView>
        </Modal>
      </KeyboardAvoidingView>
    </SafeAreaView>
  );
}
