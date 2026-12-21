// On the web, React Native's Alert does nothing. This replaces it with the browser's own dialogs:
//   one button            -> alert()
//   one action + Cancel   -> confirm()
//   several actions       -> a numbered prompt()
// Imported once, in app/_layout.tsx.
import { Alert, Platform, type AlertButton } from 'react-native';

if (Platform.OS === 'web' && typeof window !== 'undefined') {
  Alert.alert = (title: string, message?: string, buttons?: AlertButton[]) => {
    const text = [title, message].filter(Boolean).join('\n\n');
    const list = buttons ?? [];
    const cancel = list.find((b) => b.style === 'cancel');
    const actions = list.filter((b) => b !== cancel);
    if (!actions.length) {
      window.alert(text);
      cancel?.onPress?.();
      return;
    }
    if (actions.length === 1 && !cancel) {
      window.alert(text);
      actions[0].onPress?.();
      return;
    }
    if (actions.length === 1) {
      if (window.confirm(`${text}\n\n${actions[0].text ?? 'OK'}?`)) actions[0].onPress?.();
      else cancel?.onPress?.();
      return;
    }
    const answer = window.prompt(`${text}\n\n${actions.map((b, i) => `${i + 1}. ${b.text}`).join('\n')}`, '1');
    const chosen = actions[Number(answer) - 1];
    if (chosen) chosen.onPress?.();
    else cancel?.onPress?.();
  };
}
