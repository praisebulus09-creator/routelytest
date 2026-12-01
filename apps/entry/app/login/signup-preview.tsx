import { Redirect, useLocalSearchParams, useRouter } from "expo-router";
import { SignupPreviewScreen } from "../../src/features/auth/signup-preview-screen";
import { isDemoApk } from "../../src/features/first-launch/demo";
import { isPublicExperience } from "../../src/features/first-launch/experience";

export default function SignupPreviewRoute() {
  const router = useRouter();
  const { role } = useLocalSearchParams<{ role?: string }>();

  if (!isPublicExperience(role)) return <Redirect href="/select-experience" />;

  return (
    <SignupPreviewScreen
      onExit={() =>
        router.canGoBack()
          ? router.back()
          : router.replace({ pathname: "/access/[role]", params: { role } })
      }
      onLogin={() => router.replace({ pathname: "/login/[role]", params: { role } })}
      onDashboardPreview={
        __DEV__ || isDemoApk
          ? () => router.replace({ pathname: "/login/dashboard-preview", params: { role } })
          : undefined
      }
    />
  );
}
