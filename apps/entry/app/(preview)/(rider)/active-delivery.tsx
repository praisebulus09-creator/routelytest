import ActiveDeliveryRoute from "../../../../rider/app/active-delivery";
import { useRouter } from "expo-router";
import { isDemoApk } from "../../../src/features/first-launch/demo";

export default function DemoActiveDeliveryRoute() {
  const router = useRouter();
  return (
    <ActiveDeliveryRoute
      demoEnabled={isDemoApk}
      onFinish={() => router.replace({ pathname: "/demo/[role]", params: { role: "rider" } })}
    />
  );
}
