// myritmio.com/video/<join code>/ : a studio's own link (used mostly on the web).
//  Not signed in      -> create an account or sign in as a client, then join that studio.
//  Client of it       -> its home page.
//  Client elsewhere   -> "Join <studio>" (switching studio), with the code filled in.
//  Owner / admin      -> their usual start page.
import React, { useEffect } from 'react';
import { router, useLocalSearchParams } from 'expo-router';
import { Loading } from '../src/components/ui';
import { JOIN_CODE_RE, setPendingJoinCode } from '../src/lib/joinLink';
import { useSession } from '../src/lib/session';

export default function StudioLink() {
  const { code: raw } = useLocalSearchParams<{ code: string }>();
  const s = useSession();

  useEffect(() => {
    if (!s.ready || s.loading) return;
    const code = String(raw ?? '').trim().toLowerCase();
    (async () => {
      if (!JOIN_CODE_RE.test(code)) return router.replace('/');
      const role = s.profile?.role;
      if (role === 'owner' || role === 'super_admin') return router.replace('/');
      if (role === 'client' && s.org?.join_code === code && s.org.status !== 'closed') {
        await setPendingJoinCode(null);
        return router.replace('/home');
      }
      await setPendingJoinCode(code);
      await s.setPendingRole('client');
      if (!s.session) return router.replace('/auth?role=client');
      return router.replace('/onboarding/client');
    })();
  }, [raw, s.ready, s.loading, s.session, s.profile, s.org]);   // eslint-disable-line react-hooks/exhaustive-deps

  return <Loading />;
}
