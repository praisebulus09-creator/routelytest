import { useRef, useState, type ReactElement } from "react";
import { KeyboardAvoidingView, Platform, ScrollView, Text, View } from "react-native";
import { normalizePhoneNumber, phoneCountries } from "@routely/auth";
import { RoleMembershipRequestError } from "@routely/api";
import { designTokens, getFontFamily } from "@routely/design-tokens";
import { AppHeader, RoutelyButton, RoutelyTextField, PageContainer } from "@routely/ui-mobile";
import type { PublicExperience } from "../first-launch/experience";
import { experienceDetails } from "../first-launch/experience";
import { useEntryAuth } from "./auth-context";

const { colors, spacing, typography } = designTokens;

interface RegistrationScreenProps {
  experience: PublicExperience;
  onBack: () => void;
  onLogin: () => void;
  onVerified: () => void;
}

export function RegistrationScreen({
  experience,
  onBack,
  onLogin,
  onVerified,
}: RegistrationScreenProps): ReactElement {
  const { sendPhoneCode, verifyPhoneCode, refreshAccount, requestRoleMembership } = useEntryAuth();
  const [phoneInput, setPhoneInput] = useState("");
  const [normalizedPhone, setNormalizedPhone] = useState<string>();
  const [code, setCode] = useState("");
  const [error, setError] = useState<string>();
  const [pending, setPending] = useState(false);
  const [phoneVerified, setPhoneVerified] = useState(false);
  const requestInFlight = useRef(false);

  async function requestCode(): Promise<void> {
    setError(undefined);
    const phone = normalizePhoneNumber(phoneInput, "NG");
    if (!phone) {
      setError("Enter a valid phone number. Include the country code for international numbers.");
      return;
    }

    setPending(true);
    try {
      await sendPhoneCode(phone);
      setNormalizedPhone(phone);
    } catch (requestError) {
      setError(
        requestError instanceof Error
          ? requestError.message
          : "Phone verification could not be started. No account access was granted.",
      );
    } finally {
      setPending(false);
    }
  }

  async function verifyCode(): Promise<void> {
    if (requestInFlight.current || pending) return;
    if (!normalizedPhone) {
      setError("Request a verification code before continuing.");
      return;
    }
    if (!phoneVerified && !/^\d{6}$/.test(code)) {
      setError("Enter the six-digit code.");
      return;
    }

    setError(undefined);
    requestInFlight.current = true;
    setPending(true);
    try {
      if (!phoneVerified) {
        const verifiedState = await verifyPhoneCode(normalizedPhone, code);
        if (verifiedState.status !== "authenticated") {
          setError(
            verifiedState.status === "account-error"
              ? verifiedState.message
              : "Phone verification completed, but an authenticated account session could not be confirmed.",
          );
          return;
        }
        setPhoneVerified(true);
      } else {
        const refreshed = await refreshAccount();
        if (refreshed.status !== "authenticated") {
          setError(
            "Your verified phone is signed in, but account access could not be confirmed. Retry.",
          );
          return;
        }
      }

      if (experience === "customer") {
        onVerified();
        return;
      }
      if (experience !== "rider" && experience !== "owner") {
        setError("This experience cannot request customer-facing access.");
        return;
      }
      await requestRoleMembership(experience);
      onVerified();
    } catch (verificationError) {
      if (
        verificationError instanceof RoleMembershipRequestError &&
        verificationError.kind === "phone_unverified"
      ) {
        setPhoneVerified(false);
        setCode("");
      }
      setError(
        verificationError instanceof Error
          ? verificationError.message
          : "Your request could not be confirmed. Refresh account access and try again.",
      );
    } finally {
      requestInFlight.current = false;
      setPending(false);
    }
  }

  return (
    <KeyboardAvoidingView
      behavior={Platform.OS === "ios" ? "padding" : undefined}
      style={{ flex: 1 }}
    >
      <ScrollView
        contentContainerStyle={{ flexGrow: 1, paddingBottom: spacing.xl }}
        keyboardShouldPersistTaps="handled"
      >
        <PageContainer maxWidth={520}>
          <AppHeader leftLabel="Back" onLeftPress={onBack} />
          <View style={{ flex: 1, paddingTop: spacing.xl }}>
            <Text
              accessibilityRole="header"
              style={{
                color: colors.charcoal,
                fontFamily: getFontFamily("bold"),
                fontSize: typography.sizes.heading,
                lineHeight: typography.lineHeights.heading,
              }}
            >
              Verify your phone
            </Text>
            <Text
              style={{
                color: designTokens.textRoles.secondary,
                fontFamily: getFontFamily("regular"),
                fontSize: typography.sizes.body,
                lineHeight: typography.lineHeights.body,
                marginTop: spacing.sm,
              }}
            >
              Continue for {experienceDetails[experience].title}. A new account receives only the
              Customer membership. Rider and Motorcycle Owner access requires separate
              authorization; selecting an experience does not grant it.
            </Text>

            <View style={{ gap: spacing.md, marginTop: spacing.xl }}>
              <RoutelyTextField
                autoComplete="tel"
                autoCorrect={false}
                editable={!normalizedPhone && !pending}
                error={!normalizedPhone ? error : undefined}
                keyboardType="phone-pad"
                label="Phone number"
                onChangeText={setPhoneInput}
                placeholder={`${phoneCountries[0]!.callingCode} 801 234 5678`}
                value={phoneInput}
              />
              {normalizedPhone && !phoneVerified ? (
                <>
                  <Text
                    style={{
                      color: designTokens.textRoles.secondary,
                      fontFamily: getFontFamily("regular"),
                      fontSize: typography.sizes.label,
                      lineHeight: typography.lineHeights.supporting,
                    }}
                  >
                    If a verification message arrives at {normalizedPhone}, enter its six-digit
                    code.
                  </Text>
                  <RoutelyTextField
                    autoComplete="one-time-code"
                    error={error}
                    keyboardType="number-pad"
                    label="Verification code"
                    maxLength={6}
                    onChangeText={(value) => {
                      setCode(value.replace(/\D/g, "").slice(0, 6));
                      setError(undefined);
                    }}
                    placeholder="000000"
                    value={code}
                  />
                </>
              ) : null}
              {normalizedPhone && phoneVerified ? (
                <Text
                  accessibilityLiveRegion="polite"
                  style={{
                    color: designTokens.textRoles.secondary,
                    fontFamily: getFontFamily("regular"),
                    fontSize: typography.sizes.label,
                    lineHeight: typography.lineHeights.supporting,
                  }}
                >
                  Phone verified.{" "}
                  {experience === "customer"
                    ? "Continue to your account."
                    : "Submit your membership request for review."}
                </Text>
              ) : null}
            </View>

            {error && normalizedPhone ? (
              <Text
                accessibilityLiveRegion="polite"
                style={{
                  color: colors.error,
                  fontFamily: getFontFamily("medium"),
                  fontSize: typography.sizes.label,
                  lineHeight: typography.lineHeights.supporting,
                  marginTop: spacing.md,
                }}
              >
                {error}
              </Text>
            ) : null}

            <RoutelyButton
              fullWidth
              label={
                phoneVerified
                  ? experience === "customer"
                    ? "Continue to account"
                    : `Request ${experienceDetails[experience].title} access`
                  : normalizedPhone
                    ? "Verify phone"
                    : "Send verification code"
              }
              loading={pending}
              onPress={() => void (phoneVerified || normalizedPhone ? verifyCode() : requestCode())}
              style={{ marginTop: spacing.xl }}
              variant="forest"
            />
            {normalizedPhone && !phoneVerified ? (
              <RoutelyButton
                fullWidth
                label="Send a new code"
                disabled={pending}
                onPress={() => {
                  setCode("");
                  void requestCode();
                }}
                style={{ marginTop: spacing.sm }}
                variant="quiet"
              />
            ) : null}
            {error && !normalizedPhone ? (
              <Text
                accessibilityLiveRegion="polite"
                style={{
                  color: colors.error,
                  fontFamily: getFontFamily("medium"),
                  fontSize: typography.sizes.label,
                  marginTop: spacing.md,
                }}
              >
                {error}
              </Text>
            ) : null}
          </View>
          <RoutelyButton
            fullWidth
            label="Already have an account? Log in"
            onPress={onLogin}
            style={{ marginTop: spacing.xl }}
            variant="secondary"
          />
        </PageContainer>
      </ScrollView>
    </KeyboardAvoidingView>
  );
}
