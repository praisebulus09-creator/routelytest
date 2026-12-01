import { AppShell } from "@routely/ui-mobile";
import { Redirect, useLocalSearchParams, useRouter } from "expo-router";
import { RegistrationScreen } from "../../src/features/auth/registration-screen";
import { useEntryAuth } from "../../src/features/auth/auth-context";
import { isPublicExperience } from "../../src/features/first-launch/experience";

export default function RegistrationRoute() {
  const router = useRouter();
  const { role } = useLocalSearchParams<{ role: string }>();
  const { state } = useEntryAuth();

  if (!isPublicExperience(role)) return <Redirect href="/select-experience" />;
  if (role === "agent") return <Redirect href="/access/agent" />;
  if (state.status === "loading" || state.status === "account-loading") {
    return <AppShell appName="Routely" description="Loading your account." status="loading" />;
  }
  if (state.status === "authenticated" || state.status === "account-error") {
    return <Redirect href="/account" />;
  }

  return (
    <RegistrationScreen
      experience={role}
      onBack={() => router.replace({ pathname: "/access/[role]", params: { role } })}
      onLogin={() => router.replace({ pathname: "/login/[role]", params: { role } })}
      onVerified={() => router.replace("/account")}
    />
  );
}
