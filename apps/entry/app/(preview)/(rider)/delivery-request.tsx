import DeliveryRequestRoute from "../../../../rider/app/delivery-request";
import { isDemoApk } from "../../../src/features/first-launch/demo";

export default function DemoDeliveryRequestRoute() {
  return <DeliveryRequestRoute demoEnabled={isDemoApk} />;
}
