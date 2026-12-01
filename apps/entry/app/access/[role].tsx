import { AppShell } from "@routely/ui-mobile";
import { Redirect, useLocalSearchParams, useRouter } from "expo-router";
import { useState } from "react";
import { AccountAccessScreen } from "../../src/features/first-launch/account-access-screen";
import { isDemoApk } from "../../src/features/first-launch/demo";
import { useEntryAuth } from "../../src/features/auth/auth-context";
import { getSupabaseConfigurationMessage } from "../../src/features/auth/client";
import { isPublicExperience } from "../../src/features/first-launch/experience";

export default function AccountAccessRoute() {
  const router = useRouter();
  const { role, returnTo } = useLocalSearchParams<{ role: string; returnTo?: string }>();
  const [message, setMessage] = useState<string>();
  const { state } = useEntryAuth();

  if (!isPublicExperience(role)) return <Redirect href="/select-experience" />;
  if (state.status === "loading" || state.status === "account-loading") {
    return <AppShell appName="Routely" description="Loading your account." status="loading" />;
  }
  if (state.status === "authenticated" || state.status === "account-error") {
    return <Redirect href="/account" />;
  }
  const experience = role;

  function openLogin(): void {
    router.push({ pathname: "/login/[role]", params: { role: experience } });
  }

  function createAccount(): void {
    setMessage(undefined);
    if (experience === "agent") {
      setMessage("Agent access is provisioned by operations. No access was granted.");
      return;
    }
    if (isDemoApk) {
      setMessage("Phone verification is unavailable in this build. No account was created.");
      return;
    }
    router.push({ pathname: "/register/[role]", params: { role: experience } });
  }

  return (
    <AccountAccessScreen
      canCreateAccount={!isDemoApk && experience !== "agent" && state.status !== "unconfigured"}
      experience={experience}
      message={message ?? (state.status === "unconfigured" ? getSupabaseConfigurationMessage() : undefined)}
      onBack={() => {
        if (returnTo === "general") {
          router.replace("/");
        } else if (returnTo === "selection") {
          router.replace({ pathname: "/select-experience", params: { intent: "account" } });
        } else {
          router.replace({ pathname: "/welcome/[role]", params: { role: experience } });
        }
      }}
      onCreateAccount={createAccount}
      onLogin={openLogin}
      onSwitch={() => router.replace("/select-experience")}
    />
  );
}
