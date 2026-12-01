import { useCallback, useEffect, useRef, useState, type ReactElement } from "react";
import {
  BackHandler,
  Image,
  Platform,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  View,
} from "react-native";
import { useFocusEffect, useNavigation, useRouter } from "expo-router";
import { designTokens, getFontFamily } from "@routely/design-tokens";
import {
  AppearanceSwitch,
  PageContainer,
  RoutelyButton,
  RoutelyIcon,
  useAppearance,
  type RoutelyIconName,
} from "@routely/ui-mobile";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import map from "../../../assets/illustrations/sender-map.png";
import packageArtwork from "../../../assets/illustrations/quick-send.png";
import { formatExamplePrice } from "../send-package/example-pricing";
import { useDeliveryPreview } from "./delivery-preview";

const { colors, componentSizes, radius, shadows, spacing, typography } = designTokens;

const scenes = [
  {
    id: "finding",
    label: "Finding",
    title: "Finding your rider",
    detail: "We're finding a rider for your delivery.",
    icon: "search",
  },
  {
    id: "unavailable",
    label: "No riders",
    title: "No riders available",
    detail: "Please try again shortly.",
    icon: "bike",
  },
  {
    id: "matched",
    label: "Matched",
    title: "A rider is matched",
    detail: "Your rider is getting ready for pickup.",
    icon: "user",
  },
  {
    id: "transit",
    label: "On the way",
    title: "Your parcel is on the way",
    detail: "Your rider is on the way to the destination.",
    icon: "package",
  },
  {
    id: "completed",
    label: "Delivered",
    title: "Your parcel has been delivered",
    detail: "Your delivery is complete.",
    icon: "checkCircle",
  },
] as const satisfies readonly {
  id: string;
  label: string;
  title: string;
  detail: string;
  icon: RoutelyIconName;
}[];

const simulatedStages = ["finding", "matched", "transit", "completed"] as const;
const simulationIntervalMs = 5000;

export function DeliveryJourneyScreen({
  onExit,
}: {
  onExit?: () => void;
} = {}): ReactElement {
  const router = useRouter();
  const navigation = useNavigation();
  const { preview, clearPreview } = useDeliveryPreview();
  const { mode } = useAppearance();
  const accent = designTokens.appearance[mode];
  const insets = useSafeAreaInsets();
  const [current, setCurrent] = useState<(typeof scenes)[number]>(scenes[0]);
  const [autoPlay, setAutoPlay] = useState(preview !== null);
  const stageIndex = simulatedStages.findIndex((stage) => stage === current.id);
  const canAdvance = stageIndex >= 0 && stageIndex < simulatedStages.length - 1;

  const exit = useCallback(() => {
    setAutoPlay(false);
    clearPreview();
    if (onExit) onExit();
    else if (router.canGoBack()) router.back();
    else router.replace("/send-package");
  }, [clearPreview, onExit, router]);
  const exitRef = useRef(exit);
  exitRef.current = exit;

  useEffect(
    () =>
      navigation.addListener("blur", () => {
        setAutoPlay(false);
        clearPreview();
      }),
    [clearPreview, navigation],
  );

  useFocusEffect(
    useCallback(() => {
      const subscription = BackHandler.addEventListener("hardwareBackPress", () => {
        exitRef.current();
        return true;
      });
      return () => {
        subscription.remove();
        setAutoPlay(false);
      };
    }, []),
  );

  const advance = useCallback(() => {
    const nextId = simulatedStages[stageIndex + 1];
    const next = scenes.find((scene) => scene.id === nextId);
    if (next) setCurrent(next);
  }, [stageIndex]);

  useEffect(() => {
    if (!preview || !autoPlay || !canAdvance) return;
    const timer = setTimeout(advance, simulationIntervalMs);
    return () => clearTimeout(timer);
  }, [advance, autoPlay, canAdvance, preview]);

  useEffect(() => {
    if (!canAdvance) setAutoPlay(false);
  }, [canAdvance]);

  return (
    <View style={styles.page}>
      <View style={styles.header}>
        <AppearanceSwitch
          leading={
            <Pressable
              accessibilityLabel="Go back"
              accessibilityRole="button"
              onPress={exit}
              style={styles.back}
            >
              <RoutelyIcon name="arrowLeft" />
            </Pressable>
          }
        />
      </View>
      <ScrollView
        accessibilityLabel="Delivery journey content"
        contentContainerStyle={[
          styles.scrollContent,
          { paddingBottom: Math.max(insets.bottom, spacing.lg) },
        ]}
        focusable={Platform.OS === "web" ? true : undefined}
        style={styles.scroll}
      >
        <PageContainer maxWidth={componentSizes.appShellMaxWidth}>
          <Text style={styles.intro}>Demo • Example prices. No booking or live tracking.</Text>
          <Text style={styles.eyebrow}>YOUR DELIVERY JOURNEY</Text>
          <Text accessibilityRole="header" style={styles.title}>
            Every step,{"\n"}in the know.
          </Text>

          {!preview ? (
            <View style={styles.sceneOptions}>
              {scenes.map((item) => {
                const selected = item.id === current.id;
                return (
                  <Pressable
                    accessibilityLabel={`Example state: ${item.label}`}
                    accessibilityRole="button"
                    accessibilityState={{ selected }}
                    aria-pressed={selected}
                    key={item.id}
                    onPress={() => {
                      setAutoPlay(false);
                      setCurrent(item);
                    }}
                    style={[styles.sceneOption, selected && { backgroundColor: accent.primary }]}
                  >
                    <Text
                      style={[
                        styles.sceneText,
                        selected && {
                          color: accent.onPrimary,
                          fontFamily: getFontFamily("semibold"),
                        },
                      ]}
                    >
                      {item.label}
                    </Text>
                  </Pressable>
                );
              })}
            </View>
          ) : null}

          <View style={[styles.statusCard, { backgroundColor: accent.primary }]}>
            <View style={styles.statusTop}>
              <View style={[styles.statusIcon, { backgroundColor: accent.onPrimary }]}>
                <RoutelyIcon
                  color={accent.primary}
                  name={current.icon}
                  size={componentSizes.iconLarge}
                />
              </View>
              <Image
                accessibilityElementsHidden
                importantForAccessibility="no-hide-descendants"
                resizeMode="contain"
                source={packageArtwork}
                style={styles.packageArt}
              />
            </View>
            <Text
              accessibilityLiveRegion="polite"
              accessibilityRole="header"
              style={[styles.statusTitle, { color: accent.onPrimary }]}
            >
              {current.title}
            </Text>
            <Text style={[styles.statusDescription, { color: accent.onPrimary }]}>
              {current.detail}
            </Text>
          </View>

          {preview ? (
            <>
              <View style={styles.simulationActions}>
                <RoutelyButton
                  disabled={!canAdvance}
                  fullWidth
                  label="Next update"
                  onPress={() => {
                    setAutoPlay(false);
                    advance();
                  }}
                />
                <RoutelyButton
                  disabled={!canAdvance}
                  fullWidth
                  label={autoPlay ? "Pause updates" : "Play updates"}
                  onPress={() => setAutoPlay((playing) => !playing)}
                  variant="secondary"
                />
              </View>
              <View style={styles.card}>
                <Text accessibilityRole="header" style={styles.cardTitle}>
                  Delivery details
                </Text>
                <Text style={styles.bodyText}>Pickup: {preview.pickup}</Text>
                <Text style={styles.bodyText}>Drop-off: {preview.dropoff}</Text>
                <Text style={styles.bodyText}>Package: {preview.description}</Text>
                <Text style={styles.bodyText}>
                  Price: {formatExamplePrice(preview.examplePrice)}
                </Text>
              </View>
            </>
          ) : null}

          {current.id === "finding" || current.id === "unavailable" ? (
            <View style={styles.card}>
              <View style={styles.cardHeading}>
                <View style={styles.cardIcon}>
                  <RoutelyIcon name={current.id === "finding" ? "mapPin" : "history"} />
                </View>
                <View style={styles.flex}>
                  <Text style={styles.cardTitle}>
                    {current.id === "finding" ? "Looking nearby" : "When no rider is found"}
                  </Text>
                  <Text style={styles.cardSubtitle}>Delivery update</Text>
                </View>
              </View>
              <Text style={styles.bodyText}>
                {current.id === "finding"
                  ? "We're looking for a rider nearby."
                  : "Please try again when riders are available."}
              </Text>
            </View>
          ) : (
            <>
              <View style={styles.card}>
                <View style={styles.cardHeading}>
                  <View style={styles.cardIcon}>
                    <RoutelyIcon name="user" />
                  </View>
                  <View style={styles.flex}>
                    <Text style={styles.cardTitle}>Your rider</Text>
                    <Text style={styles.cardSubtitle}>
                      {preview ? preview.riderName : "Tunde A."} • Demo rider
                    </Text>
                  </View>
                </View>
              </View>
              <View style={styles.card}>
                <View style={styles.mapRow}>
                  <Image
                    accessibilityLabel="Illustrative map, not live tracking"
                    resizeMode="cover"
                    source={map}
                    style={styles.map}
                  />
                  <View style={styles.flex}>
                    <Text style={styles.cardTitle}>Delivery progress</Text>
                    <Text style={styles.bodyText}>Illustrative map, not a live route.</Text>
                  </View>
                </View>
                {current.id === "transit" || current.id === "completed" ? (
                  <View style={styles.timeline}>
                    {["Request placed", "Rider matched", "On the way", "Delivered"].map(
                      (item, index) => (
                        <View key={item} style={styles.timelineRow}>
                          <View
                            style={[
                              styles.timelineDot,
                              {
                                backgroundColor:
                                  index <= (current.id === "completed" ? 3 : 2)
                                    ? accent.primary
                                    : colors.border,
                              },
                            ]}
                          />
                          <Text
                            style={[
                              styles.timelineText,
                              index === (current.id === "completed" ? 3 : 2) &&
                                styles.currentTimeline,
                            ]}
                          >
                            {item}
                          </Text>
                        </View>
                      ),
                    )}
                  </View>
                ) : null}
              </View>
            </>
          )}
        </PageContainer>
      </ScrollView>
    </View>
  );
}

const styles = StyleSheet.create({
  page: { backgroundColor: colors.white, flex: 1 },
  header: { alignSelf: "center", maxWidth: componentSizes.appShellMaxWidth, width: "100%" },
  back: {
    alignItems: "center",
    backgroundColor: colors.container,
    borderRadius: radius.pill,
    height: componentSizes.touchTarget,
    justifyContent: "center",
    width: componentSizes.touchTarget,
  },
  scroll: { flex: 1, minHeight: 0 },
  scrollContent: { flexGrow: 1 },
  flex: { flex: 1 },
  eyebrow: {
    color: colors.forest,
    fontFamily: getFontFamily("semibold"),
    fontSize: typography.sizes.eyebrow,
    letterSpacing: typography.letterSpacing.eyebrow,
    marginTop: spacing.md,
  },
  title: {
    color: colors.charcoal,
    fontFamily: getFontFamily("bold"),
    fontSize: typography.sizes.heading,
    lineHeight: typography.lineHeights.heading,
    marginTop: spacing.xs,
  },
  intro: {
    color: designTokens.textRoles.secondary,
    fontFamily: getFontFamily("regular"),
    fontSize: typography.sizes.label,
    lineHeight: typography.lineHeights.supporting,
    marginTop: spacing.sm,
  },
  sceneOptions: {
    backgroundColor: colors.container,
    borderRadius: radius.lg,
    flexDirection: "row",
    flexWrap: "wrap",
    gap: spacing.xs,
    marginTop: spacing.lg,
    padding: spacing.xs,
  },
  simulationActions: { gap: spacing.sm, marginTop: spacing.md },
  sceneOption: {
    alignItems: "center",
    borderRadius: radius.md,
    flex: 1,
    flexBasis: "30%",
    justifyContent: "center",
    minHeight: componentSizes.touchTarget,
    paddingHorizontal: spacing.xs,
  },
  sceneText: {
    color: designTokens.textRoles.secondary,
    fontFamily: getFontFamily("medium"),
    fontSize: typography.sizes.caption,
    textAlign: "center",
  },
  statusCard: {
    borderRadius: radius.panel,
    gap: spacing.sm,
    marginTop: spacing.lg,
    overflow: "hidden",
    padding: spacing.lg,
    ...shadows.card,
  },
  statusTop: { alignItems: "flex-start", flexDirection: "row", justifyContent: "space-between" },
  statusIcon: {
    alignItems: "center",
    borderRadius: radius.lg,
    height: componentSizes.buttonHeight,
    justifyContent: "center",
    width: componentSizes.buttonHeight,
  },
  packageArt: {
    backgroundColor: colors.white,
    borderRadius: radius.lg,
    height: componentSizes.routeDecorHeight,
    width: componentSizes.routeDecorHeight,
  },
  statusTitle: {
    fontFamily: getFontFamily("bold"),
    fontSize: typography.sizes.sectionHeading,
    lineHeight: typography.lineHeights.sectionHeading,
  },
  statusDescription: {
    fontFamily: getFontFamily("regular"),
    fontSize: typography.sizes.label,
    lineHeight: typography.lineHeights.supporting,
  },
  card: {
    backgroundColor: colors.white,
    borderColor: colors.border,
    borderRadius: radius.card,
    borderWidth: componentSizes.borderWidth,
    gap: spacing.md,
    marginTop: spacing.md,
    padding: spacing.md,
    ...shadows.card,
  },
  cardHeading: { alignItems: "center", flexDirection: "row", gap: spacing.md },
  cardIcon: {
    alignItems: "center",
    backgroundColor: colors.container,
    borderRadius: radius.lg,
    height: componentSizes.touchTarget,
    justifyContent: "center",
    width: componentSizes.touchTarget,
  },
  cardTitle: {
    color: colors.charcoal,
    fontFamily: getFontFamily("semibold"),
    fontSize: typography.sizes.cardHeading,
    lineHeight: typography.lineHeights.cardHeading,
  },
  cardSubtitle: {
    color: designTokens.textRoles.secondary,
    fontFamily: getFontFamily("regular"),
    fontSize: typography.sizes.caption,
    lineHeight: typography.lineHeights.footnote,
  },
  bodyText: {
    color: designTokens.textRoles.secondary,
    fontFamily: getFontFamily("regular"),
    fontSize: typography.sizes.label,
    lineHeight: typography.lineHeights.supporting,
  },
  divider: { backgroundColor: colors.border, height: componentSizes.borderWidth },
  mapRow: { alignItems: "center", flexDirection: "row", gap: spacing.md },
  map: {
    borderRadius: radius.md,
    height: componentSizes.routeDecorHeight,
    width: componentSizes.routeDecorHeight,
  },
  timeline: { gap: spacing.sm },
  timelineRow: { alignItems: "center", flexDirection: "row", gap: spacing.sm },
  timelineDot: {
    borderRadius: radius.pill,
    height: componentSizes.innerDot,
    width: componentSizes.innerDot,
  },
  timelineText: {
    color: designTokens.textRoles.secondary,
    fontFamily: getFontFamily("medium"),
    fontSize: typography.sizes.label,
  },
  currentTimeline: { color: colors.forest, fontFamily: getFontFamily("semibold") },
  notice: {
    alignItems: "flex-start",
    backgroundColor: colors.container,
    borderRadius: radius.lg,
    flexDirection: "row",
    gap: spacing.sm,
    marginTop: spacing.lg,
    padding: spacing.md,
  },
  noticeText: {
    color: colors.forest,
    flex: 1,
    fontFamily: getFontFamily("regular"),
    fontSize: typography.sizes.caption,
    lineHeight: typography.lineHeights.footnote,
  },
});
