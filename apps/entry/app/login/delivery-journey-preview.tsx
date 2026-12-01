import { Redirect, useRouter } from "expo-router";
import { DeliveryJourneyScreen } from "../../../customer/src/features/delivery-journey/delivery-journey-screen";
import { isDemoApk } from "../../src/features/first-launch/demo";

export default function SignupDeliveryJourneyPreviewRoute() {
  const router = useRouter();

  if (!__DEV__ && !isDemoApk) return <Redirect href="/select-experience" />;

  return (
    <DeliveryJourneyScreen
      onExit={() =>
        router.canGoBack()
          ? router.back()
          : router.replace({ pathname: "/login/dashboard-preview", params: { role: "customer" } })
      }
    />
  );
}
