import { useRef, useState, type ReactElement } from "react";
import { ActivityIndicator, Text, View } from "react-native";
import {
  createDeliveryIdempotencyKey,
  createQuotationIdempotencyKey,
  requestMyDeliveryBooking,
  QuotationApiError,
  requestMyQuotation,
  type RoutelyQuotation,
  type RoutelyQuotationResult,
} from "@routely/api";
import { designTokens, getFontFamily } from "@routely/design-tokens";
import { RoutelyButton, RoutelySurface, RoutelyTextField } from "@routely/ui-mobile";
import { supabase } from "../auth/client";

const { colors, spacing, typography } = designTokens;

type QuotationState =
  | { status: "idle" }
  | { status: "loading" }
  | { status: "error"; message: string }
  | { status: "result"; result: RoutelyQuotationResult };

type BookingState =
  | { status: "idle" }
  | { status: "loading" }
  | { status: "unavailable"; reason: string }
  | { status: "error"; message: string };

const genericError = "A quotation could not be requested. Please try again.";

function isQuoteInputValid(
  pickup: string,
  destination: string,
  parcelDescription: string,
): boolean {
  return (
    pickup.trim().length > 0 &&
    pickup.trim().length <= 1000 &&
    destination.trim().length > 0 &&
    destination.trim().length <= 1000 &&
    parcelDescription.trim().length > 0 &&
    parcelDescription.trim().length <= 500
  );
}

function formatNaira(minor: string): string {
  const whole = minor.slice(0, -2) || "0";
  const fractional = minor.slice(-2).padStart(2, "0");
  return `NGN ${groupDigits(whole)}.${fractional}`;
}

function formatKilometers(meters: string): string {
  const distance = BigInt(meters);
  const whole = groupDigits((distance / 1000n).toString());
  const fraction = (distance % 1000n).toString().padStart(3, "0").replace(/0+$/, "");
  return fraction ? `${whole}.${fraction} km` : `${whole} km`;
}

function groupDigits(value: string): string {
  return value.replace(/\B(?=(\d{3})+(?!\d))/g, ",");
}

function formatTimestamp(value: string): string {
  return new Date(value).toLocaleString();
}

function getUnavailableMessage(result: RoutelyQuotationResult): string {
  if (result.status !== "unavailable") return "";
  if (result.reason === "pricing_not_configured") {
    return "Routely has not configured an approved delivery price list yet. No price was generated.";
  }
  return "A verified route-distance source is not available yet. Your draft was not saved and no price was generated.";
}

function getValidityMessage(quotation: RoutelyQuotation): string | null {
  if (quotation.validity === "expired") {
    return "This quotation has expired. Request a new quotation to check current pricing.";
  }
  if (quotation.validity === "superseded") {
    return "This quotation was superseded by a newer pricing version. Request a new quotation.";
  }
  return null;
}

function getBookingUnavailableMessage(reason: string): string {
  if (reason === "quotation_expired") {
    return "This quotation expired before booking could be checked. Request a new quotation.";
  }
  if (reason === "quotation_superseded") {
    return "This quotation was superseded. Request a new quotation before continuing.";
  }
  return "Address persistence is not approved yet. No delivery was created; your address and parcel details remain only in this draft.";
}

export function DeliveryRequestDraft({ profileId }: { profileId: string }): ReactElement {
  const [pickup, setPickup] = useState("");
  const [destination, setDestination] = useState("");
  const [parcelDescription, setParcelDescription] = useState("");
  const [touched, setTouched] = useState({ pickup: false, destination: false, parcel: false });
  const [quotationState, setQuotationState] = useState<QuotationState>({ status: "idle" });
  const [bookingState, setBookingState] = useState<BookingState>({ status: "idle" });
  const idempotencyKey = useRef<string | null>(null);
  const bookingIdempotencyKey = useRef<string | null>(null);
  const requestVersion = useRef(0);
  const inputValid = isQuoteInputValid(pickup, destination, parcelDescription);
  const loading = quotationState.status === "loading";

  function updateDraft(
    field: "pickup" | "destination" | "parcel",
    value: string,
    setValue: (next: string) => void,
  ): void {
    setValue(value);
    idempotencyKey.current = null;
    bookingIdempotencyKey.current = null;
    requestVersion.current += 1;
    setQuotationState({ status: "idle" });
    setBookingState({ status: "idle" });
    setTouched((current) => ({ ...current, [field]: true }));
  }

  async function submitQuotation(): Promise<void> {
    setTouched({ pickup: true, destination: true, parcel: true });
    if (!inputValid) return;
    if (!supabase) {
      setQuotationState({
        status: "error",
        message: "Quotation services are not configured. Your draft remains on this screen.",
      });
      return;
    }

    const key = idempotencyKey.current ?? createQuotationIdempotencyKey();
    idempotencyKey.current = key;
    const currentRequest = requestVersion.current + 1;
    requestVersion.current = currentRequest;
    setQuotationState({ status: "loading" });
    setBookingState({ status: "idle" });

    try {
      const result = await requestMyQuotation(supabase, profileId, key, {
        pickupAddress: pickup,
        destinationAddress: destination,
        parcelDescription,
      });
      if (requestVersion.current === currentRequest) {
        if (result.status === "quoted" && result.validity !== "valid") {
          idempotencyKey.current = null;
        }
        setQuotationState({ status: "result", result });
      }
    } catch (error) {
      if (requestVersion.current !== currentRequest) return;
      setQuotationState({
        status: "error",
        message: error instanceof QuotationApiError ? error.message : genericError,
      });
    }
  }

  async function submitBooking(): Promise<void> {
    if (
      quotationState.status !== "result" ||
      quotationState.result.status !== "quoted" ||
      quotationState.result.validity !== "valid"
    ) {
      return;
    }
    if (!supabase) {
      setBookingState({
        status: "error",
        message: "Delivery services are not configured. No delivery was created.",
      });
      return;
    }

    const key = bookingIdempotencyKey.current ?? createDeliveryIdempotencyKey();
    bookingIdempotencyKey.current = key;
    setBookingState({ status: "loading" });

    try {
      const result = await requestMyDeliveryBooking(
        supabase,
        profileId,
        quotationState.result.quotation_id,
        key,
      );
      setBookingState({ status: "unavailable", reason: result.reason });
    } catch (error) {
      setBookingState({
        status: "error",
        message:
          error instanceof QuotationApiError || error instanceof Error
            ? error.message
            : genericError,
      });
    }
  }

  const pickupError =
    touched.pickup && (!pickup.trim() || pickup.trim().length > 1000)
      ? "Enter a pickup address of up to 1,000 characters."
      : undefined;
  const destinationError =
    touched.destination && (!destination.trim() || destination.trim().length > 1000)
      ? "Enter a destination address of up to 1,000 characters."
      : undefined;
  const parcelError =
    touched.parcel && (!parcelDescription.trim() || parcelDescription.trim().length > 500)
      ? "Describe the parcel in up to 500 characters."
      : undefined;

  return (
    <RoutelySurface tone="muted">
      <View style={{ gap: spacing.md }}>
        <View style={{ gap: spacing.xs }}>
          <Text
            accessibilityRole="header"
            style={{
              color: colors.charcoal,
              fontFamily: getFontFamily("semibold"),
              fontSize: typography.sizes.cardHeading,
            }}
          >
            Delivery details
          </Text>
          <Text
            style={{
              color: designTokens.textRoles.secondary,
              fontFamily: getFontFamily("regular"),
              fontSize: typography.sizes.label,
              lineHeight: typography.lineHeights.supporting,
            }}
          >
            These details stay in this draft and are sent only when you request a server quotation.
            They are not saved to delivery records.
          </Text>
        </View>

        <RoutelyTextField
          label="Pickup address"
          value={pickup}
          onChangeText={(value) => updateDraft("pickup", value, setPickup)}
          onBlur={() => setTouched((current) => ({ ...current, pickup: true }))}
          error={pickupError}
          placeholder="Enter pickup details"
          autoCapitalize="words"
        />
        <RoutelyTextField
          label="Destination address"
          value={destination}
          onChangeText={(value) => updateDraft("destination", value, setDestination)}
          onBlur={() => setTouched((current) => ({ ...current, destination: true }))}
          error={destinationError}
          placeholder="Enter destination details"
          autoCapitalize="words"
        />
        <RoutelyTextField
          label="Parcel description"
          value={parcelDescription}
          onChangeText={(value) => updateDraft("parcel", value, setParcelDescription)}
          onBlur={() => setTouched((current) => ({ ...current, parcel: true }))}
          error={parcelError}
          placeholder="Describe the parcel"
          autoCapitalize="sentences"
          multiline
          textAlignVertical="top"
          style={{ minHeight: 88, paddingTop: spacing.md }}
        />

        <Text
          style={{
            color: designTokens.textRoles.secondary,
            fontFamily: getFontFamily("regular"),
            fontSize: typography.sizes.label,
            lineHeight: typography.lineHeights.supporting,
          }}
        >
          Prices use only the server-approved base fee and verified route distance. Parcel
          descriptions do not alter the price. Address saving, dispatch, rider assignment, payments,
          custody changes, and location tracking remain unavailable.
        </Text>

        {quotationState.status === "loading" ? (
          <View style={{ alignItems: "center", flexDirection: "row", gap: spacing.sm }}>
            <ActivityIndicator color={colors.forest} />
            <Text
              accessibilityLiveRegion="polite"
              style={{
                color: designTokens.textRoles.secondary,
                fontFamily: getFontFamily("regular"),
                fontSize: typography.sizes.label,
              }}
            >
              Checking quotation availability…
            </Text>
          </View>
        ) : null}

        {quotationState.status === "error" ? (
          <Text
            accessibilityLiveRegion="polite"
            style={{
              color: colors.charcoal,
              fontFamily: getFontFamily("regular"),
              fontSize: typography.sizes.label,
              lineHeight: typography.lineHeights.supporting,
            }}
          >
            {quotationState.message}
          </Text>
        ) : null}

        {quotationState.status === "result" && quotationState.result.status === "unavailable" ? (
          <Text
            accessibilityLiveRegion="polite"
            style={{
              color: colors.charcoal,
              fontFamily: getFontFamily("regular"),
              fontSize: typography.sizes.label,
              lineHeight: typography.lineHeights.supporting,
            }}
          >
            {getUnavailableMessage(quotationState.result)}
          </Text>
        ) : null}

        {quotationState.status === "result" && quotationState.result.status === "quoted" ? (
          <View accessibilityLiveRegion="polite" style={{ gap: spacing.sm }}>
            <Text
              accessibilityRole="header"
              style={{
                color: colors.charcoal,
                fontFamily: getFontFamily("semibold"),
                fontSize: typography.sizes.cardHeading,
              }}
            >
              Server-calculated quotation
            </Text>
            <Text
              style={{ color: designTokens.textRoles.secondary, fontSize: typography.sizes.label }}
            >
              Base fee: {formatNaira(quotationState.result.base_fee_minor)}
            </Text>
            <Text
              style={{ color: designTokens.textRoles.secondary, fontSize: typography.sizes.label }}
            >
              Distance ({formatKilometers(quotationState.result.distance_meters)} ×{" "}
              {formatNaira(quotationState.result.per_kilometer_fee_minor)}/km):{" "}
              {formatNaira(quotationState.result.distance_fee_minor)}
            </Text>
            <Text
              style={{
                color: colors.charcoal,
                fontFamily: getFontFamily("bold"),
                fontSize: typography.sizes.body,
              }}
            >
              Total: {formatNaira(quotationState.result.total_fee_minor)}
            </Text>
            <Text
              style={{ color: designTokens.textRoles.secondary, fontSize: typography.sizes.label }}
            >
              Pricing version {quotationState.result.pricing_rule_version} · Expires{" "}
              {formatTimestamp(quotationState.result.expires_at)}
            </Text>
            {getValidityMessage(quotationState.result) ? (
              <Text
                style={{
                  color: designTokens.textRoles.secondary,
                  fontSize: typography.sizes.label,
                }}
              >
                {getValidityMessage(quotationState.result)}
              </Text>
            ) : null}
          </View>
        ) : null}

        {bookingState.status === "loading" ? (
          <View style={{ alignItems: "center", flexDirection: "row", gap: spacing.sm }}>
            <ActivityIndicator color={colors.forest} />
            <Text
              accessibilityLiveRegion="polite"
              style={{
                color: designTokens.textRoles.secondary,
                fontFamily: getFontFamily("regular"),
                fontSize: typography.sizes.label,
              }}
            >
              Checking whether this quotation can be booked…
            </Text>
          </View>
        ) : null}

        {bookingState.status === "unavailable" ? (
          <Text
            accessibilityLiveRegion="polite"
            style={{
              color: colors.charcoal,
              fontFamily: getFontFamily("regular"),
              fontSize: typography.sizes.label,
              lineHeight: typography.lineHeights.supporting,
            }}
          >
            {getBookingUnavailableMessage(bookingState.reason)}
          </Text>
        ) : null}

        {bookingState.status === "error" ? (
          <Text
            accessibilityLiveRegion="polite"
            style={{
              color: colors.charcoal,
              fontFamily: getFontFamily("regular"),
              fontSize: typography.sizes.label,
              lineHeight: typography.lineHeights.supporting,
            }}
          >
            {bookingState.message}
          </Text>
        ) : null}

        <RoutelyButton
          label={loading ? "Requesting quotation…" : "Request quotation"}
          onPress={() => void submitQuotation()}
          loading={loading}
          disabled={loading || !inputValid}
          disabledAppearance="neutral"
          variant="forest"
          fullWidth
        />
        <RoutelyButton
          label={bookingState.status === "loading" ? "Checking booking…" : "Request delivery"}
          onPress={() => void submitBooking()}
          loading={bookingState.status === "loading"}
          variant="secondary"
          disabled={
            quotationState.status !== "result" ||
            quotationState.result.status !== "quoted" ||
            quotationState.result.validity !== "valid" ||
            bookingState.status === "loading"
          }
          disabledAppearance="neutral"
          fullWidth
        />
      </View>
    </RoutelySurface>
  );
}
