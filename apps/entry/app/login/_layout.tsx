import { Redirect, Stack, usePathname } from "expo-router";
import { isDemoApk } from "../../src/features/first-launch/demo";

const realLoginRoute = /^\/login\/(customer|rider|owner|agent)$/;

export default function LoginLayout() {
  const pathname = usePathname();
  if (!__DEV__ && !isDemoApk && !realLoginRoute.test(pathname)) {
    return <Redirect href="/select-experience" />;
  }
  return <Stack screenOptions={{ headerShown: false }} />;
}
