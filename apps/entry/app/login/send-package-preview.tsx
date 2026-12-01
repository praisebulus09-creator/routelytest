import { Redirect, useRouter } from "expo-router";
import { SendPackageScreen } from "../../../customer/src/features/send-package/send-package-screen";
import { isDemoApk } from "../../src/features/first-launch/demo";

export default function SignupSendPackagePreviewRoute() {
  const router = useRouter();

  if (!__DEV__ && !isDemoApk) return <Redirect href="/select-experience" />;

  return (
    <SendPackageScreen
      onExit={() =>
        router.canGoBack()
          ? router.back()
          : router.replace({ pathname: "/login/dashboard-preview", params: { role: "customer" } })
      }
      onOpenJourney={() => router.push("/login/delivery-journey-preview")}
    />
  );
}
