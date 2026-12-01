import { Redirect, useLocalSearchParams, useRouter } from "expo-router";
import {
  DeliveryRequestNotFoundScreen,
  DeliveryRequestScreen,
} from "../../../rider/src/features/delivery-request/delivery-request-screen";
import {
  getDeliveryRequestPreview,
  requestPreview,
} from "../../../rider/src/features/delivery-request/request-preview";
import { useRiderDeliveryDemo } from "../../../rider/src/features/active-delivery/rider-delivery-demo";
import { isDemoApk } from "../../src/features/first-launch/demo";

export default function RiderRequestPreviewRoute() {
  const router = useRouter();
  const { requestId } = useLocalSearchParams<{ requestId?: string | string[] }>();
  const { delivery, accept } = useRiderDeliveryDemo();
  if (!__DEV__ && !isDemoApk) return <Redirect href="/select-experience" />;
  const request =
    requestId === undefined
      ? requestPreview
      : typeof requestId === "string"
        ? getDeliveryRequestPreview(requestId)
        : undefined;
  const viewRequests = () => router.push("/login/rider-requests-preview");
  if (!request) return <DeliveryRequestNotFoundScreen onViewMoreRequests={viewRequests} />;
  const active = delivery && delivery.stage !== "complete";
  return (
    <DeliveryRequestScreen
      request={request}
      onBack={() =>
        router.canGoBack()
          ? router.back()
          : router.replace({ pathname: "/login/dashboard-preview", params: { role: "rider" } })
      }
      onViewMoreRequests={viewRequests}
      hasOtherDelivery={!!active && delivery.request.id !== request.id}
      resuming={!!active && delivery.request.id === request.id}
      onAccept={() => {
        accept(request);
        router.push("/login/rider-delivery-preview");
      }}
    />
  );
}
