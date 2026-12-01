import {
  createRoutelyAuthClient,
  getRoutelyAuthConfigurationStatus,
} from "@routely/auth";
import * as SecureStore from "expo-secure-store";
import { Platform } from "react-native";
import { isDemoApk } from "../first-launch/demo";

const url = process.env.EXPO_PUBLIC_SUPABASE_URL?.trim();
const anonKey = process.env.EXPO_PUBLIC_SUPABASE_ANON_KEY?.trim();
const configurationStatus = getRoutelyAuthConfigurationStatus(url, anonKey);

export const supabaseConfigurationIssue = isDemoApk
  ? "demo"
  : configurationStatus === "configured"
    ? null
    : configurationStatus;

const storage =
  Platform.OS === "web"
    ? undefined
    : {
        getItem: (key: string) => SecureStore.getItemAsync(key),
        removeItem: (key: string) => SecureStore.deleteItemAsync(key),
        setItem: (key: string, value: string) => SecureStore.setItemAsync(key, value),
      };

export const supabase =
  supabaseConfigurationIssue === null && url && anonKey
    ? createRoutelyAuthClient(url, anonKey, storage)
    : null;

export function getSupabaseConfigurationMessage(): string {
  if (supabaseConfigurationIssue === "invalid_url") {
    return "The Supabase URL is invalid. Check EXPO_PUBLIC_SUPABASE_URL in apps/entry/.env.local and restart Expo. No account data or protected experience is available.";
  }
  if (supabaseConfigurationIssue === "demo") {
    return "Authentication is disabled in this demo build. No account data or protected experience is available.";
  }
  return "Live Supabase authentication is not configured. Add EXPO_PUBLIC_SUPABASE_URL and EXPO_PUBLIC_SUPABASE_ANON_KEY to apps/entry/.env.local, then restart Expo. No account data or protected experience is available.";
}
