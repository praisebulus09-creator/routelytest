import { useState } from "react";
import { Pressable, Text, View } from "react-native";
import { Redirect, useLocalSearchParams, useRouter } from "expo-router";
import { designTokens, getFontFamily } from "@routely/design-tokens";
import { SenderDashboardScreen } from "../../../customer/src/features/dashboard/sender-dashboard-screen";
import { DashboardScreen } from "../../../rider/src/features/dashboard/dashboard-screen";
import { OwnerDashboardScreen } from "../../../owner/src/features/dashboard/dashboard-screen";
import { AgentDashboardScreen } from "../../../agent/src/features/dashboard/dashboard-screen";
import { isDemoApk } from "../../src/features/first-launch/demo";
import { isPublicExperience } from "../../src/features/first-launch/experience";
import { useRiderDeliveryDemo } from "../../../rider/src/features/active-delivery/rider-delivery-demo";

const { colors, componentSizes, spacing, typography } = designTokens;

export default function SignupDashboardPreviewRoute() {
  const router = useRouter();
  const { role } = useLocalSearchParams<{ role?: string }>();
  const [unavailable, setUnavailable] = useState(false);
  const { delivery, clear } = useRiderDeliveryDemo();

  if ((!__DEV__ && !isDemoApk) || !isPublicExperience(role)) {
    return <Redirect href="/select-experience" />;
  }

  function showUnavailable(): void {
    setUnavailable(true);
  }

  return (
    <View style={{ flex: 1 }}>
      <View style={{ backgroundColor: colors.container, padding: spacing.sm }}>
        <Text
          accessibilityLiveRegion="polite"
          style={{
            color: colors.forest,
            fontFamily: getFontFamily("medium"),
            fontSize: typography.sizes.label,
            textAlign: "center",
          }}
        >
          Demo dashboard • No account created.
        </Text>
        {unavailable ? (
          <Text
            accessibilityLiveRegion="polite"
            style={{
              color: colors.forest,
              fontFamily: getFontFamily("regular"),
              fontSize: typography.sizes.label,
              textAlign: "center",
            }}
          >
            This action is unavailable in the signup preview.
          </Text>
        ) : null}
        <Pressable
          accessibilityRole="button"
          onPress={() => {
            clear();
            router.replace("/select-experience");
          }}
          style={{
            alignItems: "center",
            minHeight: componentSizes.touchTarget,
            justifyContent: "center",
          }}
        >
          <Text style={{ color: colors.forest, fontFamily: getFontFamily("semibold") }}>
            Exit preview
          </Text>
        </Pressable>
      </View>
      {role === "customer" ? (
        <SenderDashboardScreen
          onOpenSendPackage={() => router.push("/login/send-package-preview")}
          onPreviewUnavailable={showUnavailable}
        />
      ) : null}
      {role === "owner" ? <OwnerDashboardScreen /> : null}
      {role === "agent" ? <AgentDashboardScreen /> : null}
      {role === "rider" ? (
        <DashboardScreen
          currentDelivery={delivery && delivery.stage !== "complete" ? delivery.request : null}
          onOpenRequest={() => router.push("/login/rider-request-preview")}
          onOpenDeliveries={showUnavailable}
          onOpenBikes={showUnavailable}
          onOpenDeliveryHistory={showUnavailable}
          onOpenHistoryDetail={showUnavailable}
          onOpenEarnings={showUnavailable}
          onOpenProfile={showUnavailable}
          onOpenSupport={showUnavailable}
          onOpenVerification={showUnavailable}
          onOpenDeliveryRequests={() => router.push("/login/rider-requests-preview")}
          onOpenCurrentDelivery={(hasDelivery) =>
            router.push(
              hasDelivery ? "/login/rider-delivery-preview" : "/login/rider-requests-preview",
            )
          }
          onOpenTopUp={showUnavailable}
        />
      ) : null}
    </View>
  );
}
