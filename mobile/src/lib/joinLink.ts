// The studio link on the web: myritmio.com/video/<join code>/
// The code is remembered until the client has joined (after signing in or creating an account).
import AsyncStorage from '@react-native-async-storage/async-storage';

const KEY = 'pendingJoinCode';
export const JOIN_CODE_RE = /^[a-z0-9][a-z0-9_-]{1,59}$/;

export async function setPendingJoinCode(code: string | null): Promise<void> {
  if (code) await AsyncStorage.setItem(KEY, code);
  else await AsyncStorage.removeItem(KEY);
}

export async function pendingJoinCode(): Promise<string | null> {
  return AsyncStorage.getItem(KEY);
}
