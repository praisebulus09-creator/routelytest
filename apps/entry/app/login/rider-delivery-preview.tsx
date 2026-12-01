import { Redirect, useRouter } from "expo-router";
import { ActiveDeliveryScreen } from "../../../rider/src/features/active-delivery/active-delivery-screen";
import { useRiderDeliveryDemo } from "../../../rider/src/features/active-delivery/rider-delivery-demo";
import { isDemoApk } from "../../src/features/first-launch/demo";

export default function RiderDeliveryPreviewRoute() {
  const router = useRouter();
  const { delivery, advance } = useRiderDeliveryDemo();
  if (!__DEV__ && !isDemoApk) return <Redirect href="/select-experience" />;
  if (!delivery) return <Redirect href="/login/rider-requests-preview" />;
  return (
    <ActiveDeliveryScreen
      demo={delivery}
      onAdvanceDemo={advance}
      onBack={() =>
        router.canGoBack() ? router.back() : router.replace("/login/rider-requests-preview")
      }
      onFinishDemo={() =>
        router.replace({ pathname: "/login/dashboard-preview", params: { role: "rider" } })
      }
    />
  );
}
