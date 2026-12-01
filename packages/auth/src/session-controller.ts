import type { Session } from "@supabase/supabase-js";

export type AuthSessionState<Account> =
  | { status: "loading" }
  | { status: "signed-out" }
  | { status: "session-error"; message: string }
  | { status: "account-loading"; session: Session }
  | { status: "authenticated"; session: Session; account: Account }
  | { status: "account-error"; session: Session; message: string };

export interface AuthSessionGateway<Account> {
  getSession(): Promise<{ session: Session | null; error?: unknown }>;
  subscribe(onSession: (session: Session | null) => void): () => void;
  loadAccount(session: Session): Promise<Account>;
  accountErrorMessage?(error: unknown): string;
}

export class AuthSessionController<Account> {
  private currentState: AuthSessionState<Account> = { status: "loading" };
  private readonly listeners = new Set<(state: AuthSessionState<Account>) => void>();
  private requestVersion = 0;
  private started = false;
  private unsubscribeAuth?: () => void;

  constructor(private readonly gateway: AuthSessionGateway<Account>) {}

  get state(): AuthSessionState<Account> {
    return this.currentState;
  }

  subscribe(listener: (state: AuthSessionState<Account>) => void): () => void {
    this.listeners.add(listener);
    listener(this.currentState);
    return () => this.listeners.delete(listener);
  }

  start(): Promise<AuthSessionState<Account>> {
    if (this.started) return Promise.resolve(this.currentState);

    this.started = true;
    const version = ++this.requestVersion;
    this.setState({ status: "loading" });
    try {
      this.unsubscribeAuth = this.gateway.subscribe((session) => this.onAuthChange(session));
    } catch {
      this.started = false;
      this.setState({
        status: "session-error",
        message: "Your session could not be restored. Check your connection and retry.",
      });
      return Promise.resolve(this.currentState);
    }

    return this.restore(version);
  }

  stop(): void {
    if (!this.started) return;
    this.started = false;
    this.requestVersion += 1;
    this.unsubscribeAuth?.();
    this.unsubscribeAuth = undefined;
  }

  async refresh(): Promise<AuthSessionState<Account>> {
    if (!this.started) return this.start();
    const version = ++this.requestVersion;
    this.setState({ status: "loading" });
    return this.restore(version);
  }

  async refreshAccount(): Promise<AuthSessionState<Account>> {
    if (
      this.currentState.status === "authenticated" ||
      this.currentState.status === "account-error"
    ) {
      const { session } = this.currentState;
      const version = ++this.requestVersion;
      return this.loadAccount(session, version);
    }
    return this.refresh();
  }

  async runAfterSignIn(action: () => Promise<void>): Promise<AuthSessionState<Account>> {
    await action();
    return this.refresh();
  }

  async runAfterPhoneVerification(action: () => Promise<void>): Promise<AuthSessionState<Account>> {
    await action();
    return this.refresh();
  }

  async runAfterSignOut(action: () => Promise<void>): Promise<void> {
    await action();
    this.requestVersion += 1;
    this.setState({ status: "signed-out" });
  }

  private onAuthChange(session: Session | null): void {
    if (!this.started) return;
    const version = ++this.requestVersion;
    if (!session) {
      this.setState({ status: "signed-out" });
      return;
    }
    void this.loadAccount(session, version);
  }

  private async restore(version: number): Promise<AuthSessionState<Account>> {
    try {
      const { session, error } = await this.gateway.getSession();
      if (error) throw error;
      if (!this.isCurrent(version)) return this.currentState;
      if (!session) {
        this.setState({ status: "signed-out" });
        return this.currentState;
      }
      return this.loadAccount(session, version);
    } catch {
      if (this.isCurrent(version)) {
        this.setState({
          status: "session-error",
          message: "Your session could not be restored. Check your connection and retry.",
        });
      }
      return this.currentState;
    }
  }

  private async loadAccount(session: Session, version: number): Promise<AuthSessionState<Account>> {
    if (!this.isCurrent(version)) return this.currentState;
    this.setState({ status: "account-loading", session });
    try {
      const account = await this.gateway.loadAccount(session);
      if (this.isCurrent(version)) {
        this.setState({ status: "authenticated", session, account });
      }
    } catch (error) {
      if (this.isCurrent(version)) {
        this.setState({
          status: "account-error",
          session,
          message:
            this.gateway.accountErrorMessage?.(error) ??
            "Your account could not be verified. Access remains unavailable.",
        });
      }
    }
    return this.currentState;
  }

  private isCurrent(version: number): boolean {
    return this.started && this.requestVersion === version;
  }

  private setState(state: AuthSessionState<Account>): void {
    this.currentState = state;
    for (const listener of this.listeners) listener(state);
  }
}
