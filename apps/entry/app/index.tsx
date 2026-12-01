import { Redirect, useRouter } from "expo-router";
import { GeneralWelcomeScreen } from "../src/features/first-launch/general-welcome-screen";
import { GeneralIntroScreen } from "../src/features/first-launch/general-intro-screen";
import { useEntryPreferences } from "../src/features/first-launch/entry-context";
import { useEntryAuth } from "../src/features/auth/auth-context";

export default function IndexRoute() {
  const router = useRouter();
  const { preferences } = useEntryPreferences();
  const { state } = useEntryAuth();

  if (state.status === "authenticated" || state.status === "account-error") {
    return <Redirect href="/account" />;
  }
  if (state.status === "session-error") {
    return <Redirect href="/account" />;
  }

  if (preferences.generalIntroCompletedAt === null) {
    return <GeneralIntroScreen />;
  }

  function getStarted(): void {
    router.push("/select-experience");
  }

  return <GeneralWelcomeScreen onGetStarted={getStarted} />;
}
