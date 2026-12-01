import {
  createContext,
  useCallback,
  useContext,
  useMemo,
  useState,
  type PropsWithChildren,
  type ReactElement,
} from "react";

export interface DeliveryPreview {
  pickup: string;
  dropoff: string;
  description: string;
  examplePrice: number;
  riderName: string;
}

interface DeliveryPreviewContextValue {
  preview: DeliveryPreview | null;
  startPreview: (details: DeliveryPreview) => void;
  clearPreview: () => void;
}

const DeliveryPreviewContext = createContext<DeliveryPreviewContextValue | null>(null);

export function DeliveryPreviewProvider({ children }: PropsWithChildren): ReactElement {
  const [preview, setPreview] = useState<DeliveryPreview | null>(null);
  const startPreview = useCallback((details: DeliveryPreview) => setPreview(details), []);
  const clearPreview = useCallback(() => setPreview(null), []);
  const value = useMemo(
    () => ({ preview, startPreview, clearPreview }),
    [preview, startPreview, clearPreview],
  );

  return (
    <DeliveryPreviewContext.Provider value={value}>{children}</DeliveryPreviewContext.Provider>
  );
}

export function useDeliveryPreview(): DeliveryPreviewContextValue {
  const value = useContext(DeliveryPreviewContext);
  if (!value) throw new Error("DeliveryPreviewProvider is required.");
  return value;
}
