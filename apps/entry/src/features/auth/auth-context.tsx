import {
  AuthSessionController,
  requestPhoneOtp,
  signInWithPassword as signInWithPasswordRequest,
  verifyPhoneOtp,
  type AuthSessionState,
} from "@routely/auth";
import {
  AccountApiError,
  loadMyAccount,
  requestMyRoleMembership,
  type RequestableExperience,
  type RoleMembershipRequestStatus,
  type RoutelyAccountSnapshot,
} from "@routely/api";
import type { Session } from "@supabase/supabase-js";
import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useState,
  type PropsWithChildren,
} from "react";
import { getSupabaseConfigurationMessage, supabase } from "./client";

export type EntryAuthState = AuthSessionState<RoutelyAccountSnapshot> | { status: "unconfigured" };

interface EntryAuthContextValue {
  state: EntryAuthState;
  refresh: () => Promise<EntryAuthState>;
  refreshAccount: () => Promise<EntryAuthState>;
  signIn: (identity: { phone: string } | { email: string }, password: string) => Promise<void>;
  signOut: () => Promise<void>;
  sendPhoneCode: (phone: string) => Promise<void>;
  verifyPhoneCode: (phone: string, code: string) => Promise<EntryAuthState>;
  requestRoleMembership: (
    experience: RequestableExperience,
  ) => Promise<RoleMembershipRequestStatus>;
}

const EntryAuthContext = createContext<EntryAuthContextValue | null>(null);

function createAuthSessionController() {
  const client = supabase;
  if (!client) return null;

  return new AuthSessionController<RoutelyAccountSnapshot>({
    getSession: async () => {
      const { data, error } = await client.auth.getSession();
      return { session: data.session, error };
    },
    subscribe: (onSession) => {
      const { data } = client.auth.onAuthStateChange((_event, session) => onSession(session));
      return () => data.subscription.unsubscribe();
    },
    loadAccount: (session: Session) => loadMyAccount(client, session.user.id),
    accountErrorMessage: (error) =>
      error instanceof AccountApiError
        ? error.message
        : "Your account could not be verified. Access remains unavailable.",
  });
}

export function EntryAuthProvider({ children }: PropsWithChildren) {
  const controller = useMemo(createAuthSessionController, []);
  const [state, setState] = useState<EntryAuthState>(
    controller ? controller.state : { status: "unconfigured" },
  );

  useEffect(() => {
    if (!controller) {
      setState({ status: "unconfigured" });
      return;
    }

    const unsubscribe = controller.subscribe(setState);
    void controller.start();
    return () => {
      unsubscribe();
      controller.stop();
    };
  }, [controller]);

  const refresh = useCallback(async (): Promise<EntryAuthState> => {
    if (!controller) {
      const unconfigured = { status: "unconfigured" } as const;
      setState(unconfigured);
      return unconfigured;
    }
    return controller.refresh();
  }, [controller]);

  const refreshAccount = useCallback(async (): Promise<EntryAuthState> => {
    if (!controller) {
      const unconfigured = { status: "unconfigured" } as const;
      setState(unconfigured);
      return unconfigured;
    }
    return controller.refreshAccount();
  }, [controller]);

  const signIn = useCallback(
    async (identity: { phone: string } | { email: string }, password: string) => {
      const client = supabase;
      if (!client || !controller) {
        throw new Error(getSupabaseConfigurationMessage());
      }
      await controller.runAfterSignIn(() => signInWithPasswordRequest(client, identity, password));
    },
    [controller],
  );

  const signOut = useCallback(async () => {
    const client = supabase;
    if (!client || !controller) {
      throw new Error(getSupabaseConfigurationMessage());
    }
    await controller.runAfterSignOut(async () => {
      const { error } = await client.auth.signOut();
      if (error) throw new Error("Could not sign out. Check your connection and try again.");
    });
  }, [controller]);

  const sendPhoneCode = useCallback(async (phone: string) => {
    const client = supabase;
    if (!client) throw new Error(getSupabaseConfigurationMessage());
    await requestPhoneOtp(client, phone);
  }, []);

  const verifyPhoneCode = useCallback(
    async (phone: string, code: string): Promise<EntryAuthState> => {
      const client = supabase;
      if (!client || !controller) {
        throw new Error(getSupabaseConfigurationMessage());
      }
      return controller.runAfterPhoneVerification(() => verifyPhoneOtp(client, phone, code));
    },
    [controller],
  );

  const requestRoleMembership = useCallback(
    async (experience: RequestableExperience): Promise<RoleMembershipRequestStatus> => {
      const client = supabase;
      if (!client || !controller) {
        throw new Error(getSupabaseConfigurationMessage());
      }
      const current = controller.state;
      if (current.status !== "authenticated") {
        throw new Error("Verify your phone and account before requesting role access.");
      }

      let session: Session | null = null;
      try {
        const { data, error } = await client.auth.getSession();
        if (!error) session = data.session;
      } catch {
        session = null;
      }
      if (!session || session.user.id !== current.account.profile.id) {
        await controller.refresh();
        throw new Error("Your session could not be confirmed. Refresh your account and try again.");
      }

      const result = await requestMyRoleMembership(client, session.user.id, experience);
      const refreshed = await controller.refreshAccount();
      if (refreshed.status !== "authenticated") {
        throw new Error(
          "Your request may have been received, but account access could not be refreshed.",
        );
      }
      return result.status;
    },
    [controller],
  );

  const value = useMemo(
    () => ({
      state,
      refresh,
      refreshAccount,
      signIn,
      signOut,
      sendPhoneCode,
      verifyPhoneCode,
      requestRoleMembership,
    }),
    [
      state,
      refresh,
      refreshAccount,
      signIn,
      signOut,
      sendPhoneCode,
      verifyPhoneCode,
      requestRoleMembership,
    ],
  );

  return <EntryAuthContext.Provider value={value}>{children}</EntryAuthContext.Provider>;
}

export function useEntryAuth(): EntryAuthContextValue {
  const context = useContext(EntryAuthContext);
  if (!context) {
    throw new Error("Authentication is only available inside EntryAuthProvider.");
  }
  return context;
}
