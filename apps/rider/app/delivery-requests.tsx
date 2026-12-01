import { DeliveryRequestsScreen } from "../src/features/delivery-requests/delivery-requests-screen";

export default function RiderDeliveryRequestsRoute({
  demoEnabled = __DEV__,
}: { demoEnabled?: boolean } = {}) {
  return <DeliveryRequestsScreen demoEnabled={demoEnabled} />;
}
