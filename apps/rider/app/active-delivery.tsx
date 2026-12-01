import { useRouter } from "expo-router";
import { ActiveDeliveryScreen } from "../src/features/active-delivery/active-delivery-screen";
import { useRiderDeliveryDemo } from "../src/features/active-delivery/rider-delivery-demo";

export default function ActiveDeliveryRoute({
  demoEnabled = __DEV__,
  onFinish,
}: { demoEnabled?: boolean; onFinish?: () => void } = {}) {
  const router = useRouter();
  const { delivery, advance } = useRiderDeliveryDemo();

  function goBack() {
    if (router.canGoBack()) {
      router.back();
    } else {
      router.replace("/deliveries");
    }
  }

  return (
    <ActiveDeliveryScreen
      onBack={goBack}
      demo={demoEnabled ? (delivery ?? undefined) : undefined}
      onAdvanceDemo={advance}
      onFinishDemo={onFinish ?? (() => router.replace("/dashboard"))}
    />
  );
}
