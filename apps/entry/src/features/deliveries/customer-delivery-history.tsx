import { useEffect, useRef, useState, type ReactElement } from "react";
import { ActivityIndicator, Text, View } from "react-native";
import {
  cancelMyDelivery,
  createDeliveryIdempotencyKey,
  DeliveryApiError,
  loadMyDeliveries,
  loadMyDeliveryEvents,
  type RoutelyDeliveryEvent,
  type RoutelyDeliverySummary,
} from "@routely/api";
import { designTokens, getFontFamily } from "@routely/design-tokens";
import { RoutelyButton, RoutelySurface } from "@routely/ui-mobile";
import { supabase } from "../auth/client";

const { colors, spacing, typography } = designTokens;

type DeliveryState =
  | { status: "loading" }
  | { status: "error"; message: string }
  | { status: "ready"; deliveries: RoutelyDeliverySummary[] };

type EventState =
  | { status: "loading"; deliveryId: string }
  | { status: "error"; deliveryId: string; message: string }
  | { status: "ready"; deliveryId: string; events: RoutelyDeliveryEvent[] };

const GENERIC_ERROR = "Delivery history could not be loaded. Please try again.";

function getErrorMessage(error: unknown): string {
  return error instanceof DeliveryApiError ? error.message : GENERIC_ERROR;
}

function getEventDescription(event: RoutelyDeliveryEvent): string {
  if (event.event_type === "delivery_created") {
    return `Delivery request recorded${event.to_status ? ` as ${event.to_status}` : ""}.`;
  }
  if (event.event_type === "status_changed") {
    return `Status changed${event.from_status ? ` from ${event.from_status}` : ""}${
      event.to_status ? ` to ${event.to_status}` : ""
    }.`;
  }
  return "Parcel custody transfer recorded.";
}

function formatTimestamp(value: string): string {
  return new Date(value).toLocaleString();
}

export function CustomerDeliveryHistory({
  profileId,
  allowCancellation = true,
}: {
  profileId: string;
  allowCancellation?: boolean;
}): ReactElement {
  const [deliveryState, setDeliveryState] = useState<DeliveryState>({ status: "loading" });
  const [eventState, setEventState] = useState<EventState | null>(null);
  const [reloadVersion, setReloadVersion] = useState(0);
  const eventRequestVersion = useRef(0);
  const cancellationKeys = useRef(new Map<string, string>());
  const [cancellationState, setCancellationState] = useState<
    { deliveryId: string; status: "loading" } | { deliveryId: string; status: "error"; message: string } | null
  >(null);

  useEffect(() => {
    let active = true;
    eventRequestVersion.current += 1;
    setEventState(null);
    setDeliveryState({ status: "loading" });

    if (!supabase) {
      setDeliveryState({ status: "error", message: GENERIC_ERROR });
      return () => {
        active = false;
      };
    }

    void loadMyDeliveries(supabase, profileId)
      .then((deliveries) => {
        if (active) setDeliveryState({ status: "ready", deliveries });
      })
      .catch((error: unknown) => {
        if (active) setDeliveryState({ status: "error", message: getErrorMessage(error) });
      });

    return () => {
      active = false;
      eventRequestVersion.current += 1;
    };
  }, [profileId, reloadVersion]);

  async function toggleEvents(deliveryId: string): Promise<void> {
    if (eventState?.deliveryId === deliveryId && eventState.status === "ready") {
      eventRequestVersion.current += 1;
      setEventState(null);
      return;
    }

    const requestVersion = eventRequestVersion.current + 1;
    eventRequestVersion.current = requestVersion;
    setEventState({ status: "loading", deliveryId });

    if (!supabase) {
      setEventState({ status: "error", deliveryId, message: GENERIC_ERROR });
      return;
    }

    try {
      const events = await loadMyDeliveryEvents(supabase, profileId, deliveryId);
      if (eventRequestVersion.current === requestVersion) {
        setEventState({ status: "ready", deliveryId, events });
      }
    } catch (error) {
      if (eventRequestVersion.current === requestVersion) {
        setEventState({ status: "error", deliveryId, message: getErrorMessage(error) });
      }
    }
  }

  async function retryEvents(deliveryId: string): Promise<void> {
    setEventState(null);
    await toggleEvents(deliveryId);
  }

  async function cancelDelivery(deliveryId: string): Promise<void> {
    if (!supabase) {
      setCancellationState({
        deliveryId,
        status: "error",
        message: GENERIC_ERROR,
      });
      return;
    }

    const key = cancellationKeys.current.get(deliveryId) ?? createDeliveryIdempotencyKey();
    cancellationKeys.current.set(deliveryId, key);
    setCancellationState({ deliveryId, status: "loading" });

    try {
      await cancelMyDelivery(supabase, profileId, deliveryId, key);
      cancellationKeys.current.delete(deliveryId);
      setCancellationState(null);
      setReloadVersion((version) => version + 1);
    } catch (error) {
      setCancellationState({
        deliveryId,
        status: "error",
        message: getErrorMessage(error),
      });
    }
  }

  return (
    <View style={{ gap: spacing.md }}>
      <Text
        accessibilityRole="header"
        style={{
          color: colors.charcoal,
          fontFamily: getFontFamily("semibold"),
          fontSize: typography.sizes.cardHeading,
        }}
      >
        Your delivery history
      </Text>

      {deliveryState.status === "loading" ? (
        <RoutelySurface tone="muted">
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
              Loading delivery history…
            </Text>
          </View>
        </RoutelySurface>
      ) : null}

      {deliveryState.status === "error" ? (
        <RoutelySurface tone="muted">
          <View style={{ gap: spacing.md }}>
            <Text
              accessibilityLiveRegion="polite"
              style={{
                color: designTokens.textRoles.secondary,
                fontFamily: getFontFamily("regular"),
                fontSize: typography.sizes.label,
                lineHeight: typography.lineHeights.supporting,
              }}
            >
              {deliveryState.message}
            </Text>
            <RoutelyButton
              label="Retry delivery history"
              onPress={() => setReloadVersion((version) => version + 1)}
              variant="secondary"
            />
          </View>
        </RoutelySurface>
      ) : null}

      {deliveryState.status === "ready" && deliveryState.deliveries.length === 0 ? (
        <RoutelySurface tone="muted">
          <Text
            accessibilityLiveRegion="polite"
            style={{
              color: designTokens.textRoles.secondary,
              fontFamily: getFontFamily("regular"),
              fontSize: typography.sizes.label,
              lineHeight: typography.lineHeights.supporting,
            }}
          >
            No delivery requests are available for this account.
          </Text>
        </RoutelySurface>
      ) : null}

      {deliveryState.status === "ready"
        ? deliveryState.deliveries.map((delivery) => {
            const currentEvents =
              eventState?.deliveryId === delivery.delivery_id ? eventState : null;
            const isLoadingEvents = currentEvents?.status === "loading";

            return (
              <RoutelySurface key={delivery.delivery_id}>
                <View style={{ gap: spacing.sm }}>
                  <Text
                    accessibilityRole="header"
                    style={{
                      color: colors.charcoal,
                      fontFamily: getFontFamily("semibold"),
                      fontSize: typography.sizes.label,
                    }}
                  >
                    {delivery.status}
                  </Text>
                  <Text
                    style={{
                      color: designTokens.textRoles.secondary,
                      fontFamily: getFontFamily("regular"),
                      fontSize: typography.sizes.label,
                    }}
                  >
                    {delivery.is_terminal ? "Terminal status" : "In progress"}
                  </Text>
                  <Text
                    style={{
                      color: designTokens.textRoles.secondary,
                      fontFamily: getFontFamily("regular"),
                      fontSize: typography.sizes.label,
                    }}
                  >
                    Requested {formatTimestamp(delivery.created_at)}
                  </Text>
                  <RoutelyButton
                    label={
                      isLoadingEvents
                        ? "Loading history…"
                        : currentEvents?.status === "ready"
                          ? "Hide event history"
                          : "View event history"
                    }
                    loading={isLoadingEvents}
                    onPress={() => void toggleEvents(delivery.delivery_id)}
                    variant="secondary"
                  />

                  {allowCancellation &&
                  !delivery.is_terminal &&
                  (delivery.status === "Scheduled" || delivery.status === "Searching") ? (
                    <View style={{ gap: spacing.sm }}>
                      <RoutelyButton
                        label={
                          cancellationState?.deliveryId === delivery.delivery_id &&
                          cancellationState.status === "loading"
                            ? "Cancelling delivery…"
                            : "Cancel delivery"
                        }
                        loading={
                          cancellationState?.deliveryId === delivery.delivery_id &&
                          cancellationState.status === "loading"
                        }
                        disabled={cancellationState?.status === "loading"}
                        onPress={() => void cancelDelivery(delivery.delivery_id)}
                        variant="secondary"
                      />
                      {cancellationState?.deliveryId === delivery.delivery_id &&
                      cancellationState.status === "error" ? (
                        <Text
                          accessibilityLiveRegion="polite"
                          style={{
                            color: designTokens.textRoles.secondary,
                            fontFamily: getFontFamily("regular"),
                            fontSize: typography.sizes.label,
                            lineHeight: typography.lineHeights.supporting,
                          }}
                        >
                          {cancellationState.message}
                        </Text>
                      ) : null}
                    </View>
                  ) : null}

                  {currentEvents?.status === "error" ? (
                    <View style={{ gap: spacing.sm }}>
                      <Text
                        accessibilityLiveRegion="polite"
                        style={{
                          color: designTokens.textRoles.secondary,
                          fontFamily: getFontFamily("regular"),
                          fontSize: typography.sizes.label,
                          lineHeight: typography.lineHeights.supporting,
                        }}
                      >
                        {currentEvents.message}
                      </Text>
                      <RoutelyButton
                        label="Retry event history"
                        onPress={() => void retryEvents(delivery.delivery_id)}
                        variant="secondary"
                      />
                    </View>
                  ) : null}

                  {currentEvents?.status === "ready" ? (
                    currentEvents.events.length === 0 ? (
                      <Text
                        style={{
                          color: designTokens.textRoles.secondary,
                          fontFamily: getFontFamily("regular"),
                          fontSize: typography.sizes.label,
                        }}
                      >
                        No events are available.
                      </Text>
                    ) : (
                      <View style={{ gap: spacing.sm }}>
                        {currentEvents.events.map((event) => (
                          <View key={event.event_id} style={{ gap: spacing.xs }}>
                            <Text
                              style={{
                                color: colors.charcoal,
                                fontFamily: getFontFamily("medium"),
                                fontSize: typography.sizes.label,
                              }}
                            >
                              {getEventDescription(event)}
                            </Text>
                            <Text
                              style={{
                                color: designTokens.textRoles.secondary,
                                fontFamily: getFontFamily("regular"),
                                fontSize: typography.sizes.label,
                              }}
                            >
                              {formatTimestamp(event.server_recorded_at)}
                            </Text>
                          </View>
                        ))}
                      </View>
                    )
                  ) : null}
                </View>
              </RoutelySurface>
            );
          })
        : null}
    </View>
  );
}
