import RiderDeliveryRequestsRoute from "../../../../rider/app/delivery-requests";
import { isDemoApk } from "../../../src/features/first-launch/demo";

export default function DemoDeliveryRequestsRoute() {
  return <RiderDeliveryRequestsRoute demoEnabled={isDemoApk} />;
}
