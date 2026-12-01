import { LoginScreen, AppShell } from "@routely/ui-mobile";
import { normalizePhoneNumber, phoneCountries } from "@routely/auth";
import { Redirect, useLocalSearchParams, useRouter } from "expo-router";
import { AccountStatusScreen } from "../../src/features/account/account-screen";
import { useEntryAuth } from "../../src/features/auth/auth-context";
import { isPublicExperience } from "../../src/features/first-launch/experience";

export default function EntryLoginRoute() {
  const router = useRouter();
  const { role } = useLocalSearchParams<{ role: string }>();
  const auth = useEntryAuth();

  if (!isPublicExperience(role)) return <Redirect href="/select-experience" />;
  if (auth.state.status === "loading" || auth.state.status === "account-loading") {
    return <AppShell appName="Routely" description="Loading your account." status="loading" />;
  }
  if (auth.state.status === "authenticated" || auth.state.status === "account-error") {
    return <Redirect href="/account" />;
  }
  if (auth.state.status === "session-error") {
    return (
      <AccountStatusScreen
        title="Session unavailable"
        message={auth.state.message}
        onRetry={() => void auth.refresh()}
      />
    );
  }

  return (
    <LoginScreen
      countries={phoneCountries}
      onBack={() => (router.canGoBack() ? router.back() : router.replace("/select-experience"))}
      onCreateAccount={
        role === "agent"
          ? undefined
          : () => router.push({ pathname: "/register/[role]", params: { role } })
      }
      onLogin={async (identity, password) => {
        if ("phone" in identity) {
          const country = phoneCountries.find((item) => item.country === identity.country);
          if (!country) throw new Error("Choose a valid country.");
          const phone = normalizePhoneNumber(identity.phone, country.country);
          if (!phone) throw new Error("Enter a valid phone number or email address.");
          await auth.signIn({ phone }, password);
        } else {
          await auth.signIn({ email: identity.email }, password);
        }
      }}
      passwordSignInAvailable={auth.state.status !== "unconfigured"}
      recoveryAvailable={false}
      onRecovery={async () => {
        throw new Error("Password recovery is not configured. Contact support.");
      }}
    />
  );
}
