import { AppShell } from "@routely/ui-mobile";
import { Redirect, useLocalSearchParams, useRouter } from "expo-router";
import { AccountStatusScreen } from "../../src/features/account/account-screen";
import { useEntryAuth } from "../../src/features/auth/auth-context";
import {
  WorkspaceScreen,
  type WorkspaceExperience,
} from "../../src/features/workspace/workspace-screen";
import { getWorkspaceRouteDecision } from "@routely/api";

function isWorkspaceExperience(value: string): value is WorkspaceExperience {
  return value === "customer" || value === "rider" || value === "owner" || value === "agent";
}

export default function WorkspaceRoute() {
  const router = useRouter();
  const { role } = useLocalSearchParams<{ role: string }>();
  const { state, refresh } = useEntryAuth();
  const account = state.status === "authenticated" ? state.account : undefined;
  const decision = getWorkspaceRouteDecision(state.status, role, account);

  if (decision === "loading") {
    return <AppShell appName="Routely" description="Verifying account access." status="loading" />;
  }
  if (decision === "login") {
    return <Redirect href={{ pathname: "/login/[role]", params: { role } }} />;
  }
  if (decision === "session-error") {
    return (
      <AccountStatusScreen
        title="Session unavailable"
        message={state.status === "session-error" ? state.message : "Your session is unavailable."}
        onRetry={() => void refresh()}
      />
    );
  }
  if (decision === "account-error") {
    return (
      <AccountStatusScreen
        title="Account could not be verified"
        message={
          state.status === "account-error" ? state.message : "Your account could not be verified."
        }
        onRetry={() => void refresh()}
      />
    );
  }
  if (decision !== "allow" || state.status !== "authenticated" || !isWorkspaceExperience(role)) {
    return <Redirect href="/account" />;
  }

  return (
    <WorkspaceScreen
      experience={role}
      onAccount={() => router.push("/account")}
      profile={state.account.profile}
    />
  );
}
