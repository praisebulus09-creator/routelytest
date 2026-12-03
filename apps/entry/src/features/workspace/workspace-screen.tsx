import type { ReactElement } from "react";
import { ScrollView, Text, View } from "react-native";
import { AppHeader, PageContainer, RoutelySurface } from "@routely/ui-mobile";
import { designTokens, getFontFamily } from "@routely/design-tokens";
import type { RoutelyAccountProfile } from "@routely/api";
import { CustomerDeliveryHistory } from "../deliveries/customer-delivery-history";
import { DeliveryRequestDraft } from "../deliveries/delivery-request-draft";

const { colors, spacing, typography } = designTokens;

export type WorkspaceExperience = "customer" | "rider" | "owner" | "agent";

const experienceContent: Record<
  WorkspaceExperience,
  { title: string; description: string; areas: { title: string; status: string }[] }
> = {
  customer: {
    title: "Customer",
    description:
      "Your account is connected. You can request a quotation, but delivery booking and address saving are not available.",
    areas: [{ title: "Business account", status: "Merchant onboarding is not available yet." }],
  },
  rider: {
    title: "Rider",
    description: "Rider access is verified from your account. Operational services remain gated.",
    areas: [
      { title: "Verification", status: "Rider verification submissions are not available yet." },
      {
        title: "Delivery opportunities",
        status: "Assigned delivery history is connected below; offers and execution remain gated.",
      },
      { title: "Earnings", status: "Earnings, wallet, and payout services are not available." },
    ],
  },
  owner: {
    title: "Motorcycle owner",
    description: "Owner access is verified from your account. Fleet operations remain gated.",
    areas: [
      { title: "Motorcycles", status: "Motorcycle registration and review are not available yet." },
      { title: "Rider assignments", status: "Assignments and fleet activity are not connected." },
      { title: "Obligations", status: "Financing and settlement services are not available." },
    ],
  },
  agent: {
    title: "Agent",
    description:
      "This account has an Agent staff membership. Operational permissions are not available here.",
    areas: [
      {
        title: "Assigned responsibilities",
        status: "Agent assignments and field tasks are not connected.",
      },
      {
        title: "Onboarding support",
        status: "Rider and owner submissions are not available for review.",
      },
      { title: "Reports", status: "Operational reporting is not available." },
    ],
  },
};

export function WorkspaceScreen({
  experience,
  profile,
  onAccount,
}: {
  experience: WorkspaceExperience;
  profile: RoutelyAccountProfile;
  onAccount: () => void;
}): ReactElement {
  const content = experienceContent[experience];
  const name = profile.display_name?.trim();

  return (
    <ScrollView contentContainerStyle={{ flexGrow: 1, paddingBottom: spacing.xl }}>
      <PageContainer maxWidth={640}>
        <AppHeader rightLabel="Account" onRightPress={onAccount} />
        <View style={{ gap: spacing.md, paddingTop: spacing.lg }}>
          <Text
            accessibilityRole="header"
            style={{
              color: colors.charcoal,
              fontFamily: getFontFamily("bold"),
              fontSize: typography.sizes.heading,
              lineHeight: typography.lineHeights.heading,
            }}
          >
            {name ? `Welcome, ${name}` : `${content.title} workspace`}
          </Text>
          <Text
            style={{
              color: designTokens.textRoles.secondary,
              fontFamily: getFontFamily("regular"),
              fontSize: typography.sizes.body,
              lineHeight: typography.lineHeights.body,
            }}
          >
            {content.description}
          </Text>

          <RoutelySurface tone="muted">
            <Text
              style={{
                color: colors.charcoal,
                fontFamily: getFontFamily("semibold"),
                fontSize: typography.sizes.cardHeading,
              }}
            >
              Services unavailable
            </Text>
            <Text
              style={{
                color: designTokens.textRoles.secondary,
                fontFamily: getFontFamily("regular"),
                fontSize: typography.sizes.label,
                lineHeight: typography.lineHeights.supporting,
                marginTop: spacing.xs,
              }}
            >
              Booking, dispatch, rider assignment, payments, and delivery progress remain
              unavailable. Customers may cancel eligible pre-assignment requests.
            </Text>
          </RoutelySurface>

          {experience === "customer" ? (
            <>
              <DeliveryRequestDraft key={profile.id} profileId={profile.id} />
              <CustomerDeliveryHistory key={profile.id} profileId={profile.id} />
            </>
          ) : null}

          {experience === "rider" ? (
            <CustomerDeliveryHistory key={profile.id} profileId={profile.id} allowCancellation={false} />
          ) : null}

          {content.areas.map((area) => (
            <RoutelySurface key={area.title}>
              <Text
                accessibilityRole="header"
                style={{
                  color: colors.charcoal,
                  fontFamily: getFontFamily("semibold"),
                  fontSize: typography.sizes.cardHeading,
                }}
              >
                {area.title}
              </Text>
              <Text
                style={{
                  color: designTokens.textRoles.secondary,
                  fontFamily: getFontFamily("regular"),
                  fontSize: typography.sizes.label,
                  lineHeight: typography.lineHeights.supporting,
                  marginTop: spacing.xs,
                }}
              >
                {area.status}
              </Text>
            </RoutelySurface>
          ))}
        </View>
      </PageContainer>
    </ScrollView>
  );
}
