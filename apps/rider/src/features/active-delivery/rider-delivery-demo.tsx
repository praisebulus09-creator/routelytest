import {
  createContext,
  useCallback,
  useContext,
  useMemo,
  useState,
  type PropsWithChildren,
  type ReactElement,
} from "react";
import type { DeliveryRequestPreview } from "../delivery-request/request-preview";
import { journeyStages, type JourneyStage } from "./journey-preview";

export interface RiderDeliveryDemo {
  request: DeliveryRequestPreview;
  stage: JourneyStage;
}

interface RiderDeliveryDemoContextValue {
  delivery: RiderDeliveryDemo | null;
  accept: (request: DeliveryRequestPreview) => void;
  advance: () => void;
  clear: () => void;
}

const RiderDeliveryDemoContext = createContext<RiderDeliveryDemoContextValue | null>(null);

export function RiderDeliveryDemoProvider({ children }: PropsWithChildren): ReactElement {
  const [delivery, setDelivery] = useState<RiderDeliveryDemo | null>(null);
  const accept = useCallback((request: DeliveryRequestPreview) => {
    setDelivery((current) =>
      current && current.stage !== "complete" ? current : { request, stage: "to-pickup" },
    );
  }, []);
  const advance = useCallback(() => {
    setDelivery((current) => {
      if (!current) return current;
      const index = journeyStages.findIndex((stage) => stage.id === current.stage);
      const next = journeyStages[index + 1];
      return next ? { ...current, stage: next.id } : current;
    });
  }, []);
  const clear = useCallback(() => setDelivery(null), []);
  const value = useMemo(
    () => ({ delivery, accept, advance, clear }),
    [delivery, accept, advance, clear],
  );

  return (
    <RiderDeliveryDemoContext.Provider value={value}>{children}</RiderDeliveryDemoContext.Provider>
  );
}

export function useRiderDeliveryDemo(): RiderDeliveryDemoContextValue {
  const value = useContext(RiderDeliveryDemoContext);
  if (!value) throw new Error("RiderDeliveryDemoProvider is required.");
  return value;
}
