import { useRef, useState } from "react";
import { Redirect, useRouter } from "expo-router";
import { AppShell } from "@routely/ui-mobile";
import type { RequestableExperience } from "@routely/api";
import { AccountScreen, AccountStatusScreen } from "../src/features/account/account-screen";
import { useEntryAuth } from "../src/features/auth/auth-context";
import { getSupabaseConfigurationMessage } from "../src/features/auth/client";
import { isPublicExperience } from "../src/features/first-launch/experience";

export default function AccountRoute() {
  const router = useRouter();
  const { state, refresh, refreshAccount, requestRoleMembership, signOut } = useEntryAuth();
  const [signOutError, setSignOutError] = useState<string>();
  const [roleRequestPending, setRoleRequestPending] = useState<RequestableExperience | null>(null);
  const [roleRequestError, setRoleRequestError] = useState<{
    experience: RequestableExperience;
    message: string;
  }>();
  const roleRequestInFlight = useRef(false);

  if (state.status === "loading" || state.status === "account-loading") {
    return <AppShell appName="Routely" description="Loading your account." status="loading" />;
  }
  if (state.status === "unconfigured") {
    return (
      <AccountStatusScreen
        title="Authentication unavailable"
        message={getSupabaseConfigurationMessage()}
      />
    );
  }
  if (state.status === "signed-out") {
    return <Redirect href="/select-experience" />;
  }
  if (state.status === "session-error") {
    return (
      <AccountStatusScreen
        title="Session unavailable"
        message={state.message}
        onRetry={() => void refresh()}
      />
    );
  }
  if (state.status === "account-error") {
    return (
      <AccountStatusScreen
        title="Account could not be verified"
        message={signOutError ? `${state.message} ${signOutError}` : state.message}
        onRetry={() => void refreshAccount()}
        onSignOut={() => {
          setSignOutError(undefined);
          void signOut().catch((error: unknown) =>
            setSignOutError(
              error instanceof Error ? error.message : "Could not sign out. Try again.",
            ),
          );
        }}
      />
    );
  }

  return (
    <AccountScreen
      account={state.account}
      roleRequestError={roleRequestError}
      roleRequestPending={roleRequestPending}
      signOutError={signOutError}
      onRequestRoleMembership={async (experience) => {
        if (roleRequestInFlight.current) return;
        roleRequestInFlight.current = true;
        setRoleRequestPending(experience);
        setRoleRequestError(undefined);
        try {
          await requestRoleMembership(experience);
        } catch (error) {
          setRoleRequestError({
            experience,
            message:
              error instanceof Error
                ? error.message
                : "Your request could not be confirmed. Refresh account access and try again.",
          });
        } finally {
          roleRequestInFlight.current = false;
          setRoleRequestPending(null);
        }
      }}
      onOpenExperience={(experience) => {
        if (!isPublicExperience(experience)) return;
        router.push({ pathname: "/workspace/[role]", params: { role: experience } });
      }}
      onRetry={() => {
        setSignOutError(undefined);
        void refreshAccount();
      }}
      onSignOut={() => {
        setSignOutError(undefined);
        void signOut().catch((error: unknown) =>
          setSignOutError(
            error instanceof Error ? error.message : "Could not sign out. Try again.",
          ),
        );
      }}
    />
  );
}
