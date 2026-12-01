import { useRouter } from "expo-router";
import { useState } from "react";
import { RoleSelectionScreen } from "../src/features/first-launch/role-selection-screen";
import { useEntryPreferences } from "../src/features/first-launch/entry-context";
import { useEntryAuth } from "../src/features/auth/auth-context";
import { hasActiveCustomerFacingMembership } from "@routely/api";

export default function SelectExperienceRoute() {
  const router = useRouter();
  const { selectExperience } = useEntryPreferences();
  const { state } = useEntryAuth();
  const [error, setError] = useState<string>();

  async function continueWithExperience(experience: Parameters<typeof selectExperience>[0]) {
    setError(undefined);
    try {
      await selectExperience(experience);
      if (state.status === "authenticated") {
        if (
          experience !== "agent" &&
          hasActiveCustomerFacingMembership(state.account.access, experience)
        ) {
          router.replace({ pathname: "/workspace/[role]", params: { role: experience } });
        } else {
          router.replace("/account");
        }
        return;
      }
      if (state.status === "account-error" || state.status === "session-error") {
        router.replace("/account");
        return;
      }
      router.push({ pathname: "/login/[role]", params: { role: experience } });
    } catch {
      setError("Your experience could not be saved. Check storage access and try again.");
    }
  }

  return <RoleSelectionScreen error={error} onContinue={continueWithExperience} />;
}
