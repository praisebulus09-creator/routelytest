import type { ReactElement } from "react";
import { ScrollView, Text, View } from "react-native";
import {
  AppHeader,
  PageContainer,
  RoutelyButton,
  RoutelyLogo,
  RoutelySurface,
} from "@routely/ui-mobile";
import { designTokens, getFontFamily } from "@routely/design-tokens";
import type { RequestableExperience, RoutelyAccountSnapshot } from "@routely/api";
import type { PublicExperience } from "../first-launch/experience";

const { colors, spacing, typography } = designTokens;

const experiences: {
  experience: PublicExperience;
  title: string;
  roleCode: string;
}[] = [
  { experience: "customer", title: "Customer", roleCode: "customer" },
  { experience: "rider", title: "Rider", roleCode: "rider" },
  { experience: "owner", title: "Motorcycle owner", roleCode: "motorcycle_owner" },
  { experience: "agent", title: "Agent", roleCode: "agent" },
];

interface AccountScreenProps {
  account: RoutelyAccountSnapshot;
  roleRequestError?: { experience: RequestableExperience; message: string };
  roleRequestPending?: RequestableExperience | null;
  signOutError?: string;
  onRequestRoleMembership?: (experience: RequestableExperience) => void;
  onOpenExperience: (experience: PublicExperience) => void;
  onRetry: () => void;
  onSignOut: () => void;
}

function BodyText({ children }: { children: string }): ReactElement {
  return (
    <Text
      style={{
        color: designTokens.textRoles.secondary,
        fontFamily: getFontFamily("regular"),
        fontSize: typography.sizes.body,
        lineHeight: typography.lineHeights.body,
      }}
    >
      {children}
    </Text>
  );
}

export function AccountScreen({
  account,
  roleRequestError,
  roleRequestPending,
  signOutError,
  onRequestRoleMembership,
  onOpenExperience,
  onRetry,
  onSignOut,
}: AccountScreenProps): ReactElement {
  const displayName = account.profile.display_name?.trim();
  const greeting = displayName || "Your Routely account";
  const phoneVerified = account.profile.contact_points.some(
    (point) => point.kind === "phone" && point.verified,
  );

  return (
    <ScrollView contentContainerStyle={{ flexGrow: 1, paddingBottom: spacing.xl }}>
      <PageContainer maxWidth={640}>
        <AppHeader rightLabel="Refresh" onRightPress={onRetry} />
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
            {greeting}
          </Text>
          <BodyText>{`Account status: ${account.profile.account_status}`}</BodyText>

          <Text
            accessibilityRole="header"
            style={{
              color: colors.charcoal,
              fontFamily: getFontFamily("semibold"),
              fontSize: typography.sizes.sectionHeading,
              marginTop: spacing.md,
            }}
          >
            Your authorized experiences
          </Text>
          {experiences.map(({ experience, title, roleCode }) => {
            const active =
              account.access.account_active &&
              account.access.customer_facing_roles.includes(roleCode);
            const pending = account.access.pending_roles.includes(roleCode);
            const staffRoleRecorded =
              experience === "agent" && account.access.staff_roles.includes(roleCode);
            const canOpen =
              active ||
              (experience === "agent" && account.access.account_active && staffRoleRecorded);
            const requestable = experience === "rider" || experience === "owner";
            const status = !account.access.account_active
              ? "Account restricted; role access is unavailable"
              : active
                ? requestable
                  ? "Approved"
                  : "Authorized"
                : pending
                  ? "Pending review"
                  : staffRoleRecorded
                    ? "Staff membership recorded; operational actions are unavailable"
                    : experience === "agent"
                      ? "Operations-provisioned"
                      : "No active or pending access";

            return (
              <RoutelySurface key={experience} tone={active ? "default" : "muted"}>
                <View style={{ gap: spacing.sm }}>
                  <Text
                    accessibilityRole="header"
                    style={{
                      color: colors.charcoal,
                      fontFamily: getFontFamily("semibold"),
                      fontSize: typography.sizes.cardHeading,
                    }}
                  >
                    {title}
                  </Text>
                  <BodyText>{status}</BodyText>
                  {canOpen ? (
                    <RoutelyButton
                      label={
                        experience === "agent" ? "Open Agent workspace" : `Open ${title} experience`
                      }
                      onPress={() => onOpenExperience(experience)}
                      variant="forest"
                    />
                  ) : null}
                  {requestable &&
                  account.access.account_active &&
                  !active &&
                  !pending &&
                  phoneVerified &&
                  onRequestRoleMembership ? (
                    <RoutelyButton
                      disabled={roleRequestPending !== undefined && roleRequestPending !== null}
                      label={`Request ${title} access`}
                      loading={roleRequestPending === experience}
                      onPress={() => onRequestRoleMembership(experience)}
                      variant="forest"
                    />
                  ) : null}
                  {requestable &&
                  account.access.account_active &&
                  !active &&
                  !pending &&
                  !phoneVerified ? (
                    <BodyText>Verify a phone number before requesting access.</BodyText>
                  ) : null}
                  {roleRequestError?.experience === experience ? (
                    <Text
                      accessibilityLiveRegion="polite"
                      style={{
                        color: colors.error,
                        fontFamily: getFontFamily("medium"),
                        fontSize: typography.sizes.label,
                      }}
                    >
                      {roleRequestError.message}
                    </Text>
                  ) : null}
                </View>
              </RoutelySurface>
            );
          })}

          {account.access.customer_facing_roles.includes("customer") ? (
            <RoutelySurface tone="muted">
              <Text
                accessibilityRole="header"
                style={{
                  color: colors.charcoal,
                  fontFamily: getFontFamily("semibold"),
                  fontSize: typography.sizes.cardHeading,
                }}
              >
                Business account
              </Text>
              <View style={{ marginTop: spacing.sm }}>
                <BodyText>
                  Merchant onboarding and business tools are not connected yet. No business access
                  or delivery service is enabled here.
                </BodyText>
              </View>
            </RoutelySurface>
          ) : null}

          <RoutelySurface tone="muted">
            <Text
              accessibilityRole="header"
              style={{
                color: colors.charcoal,
                fontFamily: getFontFamily("semibold"),
                fontSize: typography.sizes.cardHeading,
              }}
            >
              Restricted areas
            </Text>
            <View style={{ gap: spacing.sm, marginTop: spacing.sm }}>
              <BodyText>
                Admin and Operations tools are not available in this app experience. Partner access
                is not configured. Role selection never grants access.
              </BodyText>
            </View>
          </RoutelySurface>

          {signOutError ? (
            <Text
              accessibilityLiveRegion="polite"
              style={{
                color: colors.error,
                fontFamily: getFontFamily("medium"),
                fontSize: typography.sizes.label,
              }}
            >
              {signOutError}
            </Text>
          ) : null}
          <RoutelyButton fullWidth label="Sign out" onPress={onSignOut} variant="secondary" />
        </View>
      </PageContainer>
    </ScrollView>
  );
}

export function AccountStatusScreen({
  title,
  message,
  onRetry,
  onSignOut,
}: {
  title: string;
  message: string;
  onRetry?: () => void;
  onSignOut?: () => void;
}): ReactElement {
  return (
    <View style={{ backgroundColor: colors.white, flex: 1, justifyContent: "center" }}>
      <PageContainer maxWidth={480}>
        <RoutelyLogo width={156} />
        <Text
          accessibilityRole="header"
          style={{
            color: colors.charcoal,
            fontFamily: getFontFamily("bold"),
            fontSize: typography.sizes.heading,
            lineHeight: typography.lineHeights.heading,
            marginTop: spacing.xl,
          }}
        >
          {title}
        </Text>
        <Text
          accessibilityLiveRegion="polite"
          style={{
            color: designTokens.textRoles.secondary,
            fontFamily: getFontFamily("regular"),
            fontSize: typography.sizes.body,
            lineHeight: typography.lineHeights.body,
            marginTop: spacing.sm,
          }}
        >
          {message}
        </Text>
        {onRetry ? (
          <RoutelyButton
            fullWidth
            label="Try again"
            onPress={onRetry}
            style={{ marginTop: spacing.xl }}
            variant="forest"
          />
        ) : null}
        {onSignOut ? (
          <RoutelyButton
            fullWidth
            label="Sign out"
            onPress={onSignOut}
            style={{ marginTop: spacing.sm }}
            variant="secondary"
          />
        ) : null}
      </PageContainer>
    </View>
  );
}
