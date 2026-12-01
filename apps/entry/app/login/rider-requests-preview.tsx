import { Redirect, useRouter } from "expo-router";
import { DeliveryRequestsScreen } from "../../../rider/src/features/delivery-requests/delivery-requests-screen";
import { isDemoApk } from "../../src/features/first-launch/demo";

export default function RiderRequestsPreviewRoute() {
  const router = useRouter();
  if (!__DEV__ && !isDemoApk) return <Redirect href="/select-experience" />;
  return (
    <DeliveryRequestsScreen
      demoEnabled
      onBack={() =>
        router.canGoBack()
          ? router.back()
          : router.replace({ pathname: "/login/dashboard-preview", params: { role: "rider" } })
      }
      onOpenRequest={(requestId) =>
        router.push({ pathname: "/login/rider-request-preview", params: { requestId } })
      }
    />
  );
}
