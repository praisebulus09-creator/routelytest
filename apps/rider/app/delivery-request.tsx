import { useLocalSearchParams, useRouter } from "expo-router";
import {
  DeliveryRequestNotFoundScreen,
  DeliveryRequestScreen,
} from "../src/features/delivery-request/delivery-request-screen";
import {
  getDeliveryRequestPreview,
  requestPreview,
} from "../src/features/delivery-request/request-preview";
import { useRiderDeliveryDemo } from "../src/features/active-delivery/rider-delivery-demo";

export default function DeliveryRequestRoute({
  demoEnabled = __DEV__,
}: { demoEnabled?: boolean } = {}) {
  const router = useRouter();
  const { delivery, accept } = useRiderDeliveryDemo();
  const { requestId } = useLocalSearchParams<{ requestId?: string | string[] }>();
  const request =
    requestId === undefined
      ? requestPreview
      : typeof requestId === "string"
        ? getDeliveryRequestPreview(requestId)
        : undefined;

  function goBack() {
    if (router.canGoBack()) {
      router.back();
    } else {
      router.replace("/dashboard");
    }
  }

  if (!request) {
    return (
      <DeliveryRequestNotFoundScreen onViewMoreRequests={() => router.push("/delivery-requests")} />
    );
  }

  return (
    <DeliveryRequestScreen
      onBack={goBack}
      onViewMoreRequests={() => router.push("/delivery-requests")}
      request={request}
      hasOtherDelivery={
        !!delivery && delivery.stage !== "complete" && delivery.request.id !== request.id
      }
      resuming={!!delivery && delivery.stage !== "complete" && delivery.request.id === request.id}
      onAccept={
        demoEnabled
          ? () => {
              accept(request);
              router.push("/active-delivery");
            }
          : undefined
      }
    />
  );
}
