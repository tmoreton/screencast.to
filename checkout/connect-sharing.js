import { clearPendingSharing, rememberPendingSharing } from './sharing-pending.js';

const CHALLENGE = /^[A-Za-z0-9_-]{43}$/;
const STATE = /^[A-Za-z0-9_-]{32,128}$/;
const OPAQUE = /^[A-Za-z0-9_-]{32,2048}$/;

export function sharingContext(search) {
  const params = new URLSearchParams(search);
  const keys = ['code_challenge', 'state', 'restore'];
  if ([...params.keys()].some((key) => !keys.includes(key)) ||
      keys.some((key) => params.getAll(key).length > 1)) return null;
  const codeChallenge = params.get('code_challenge');
  const state = params.get('state');
  const restore = params.get('restore');
  if ((codeChallenge !== null || state !== null) &&
      (!CHALLENGE.test(codeChallenge || '') || !STATE.test(state || ''))) return null;
  if (restore !== null && !OPAQUE.test(restore)) return null;
  return { codeChallenge, state, restore };
}

export function sharingCallback(value, expectedState) {
  if (typeof value !== 'string' || !STATE.test(expectedState || '')) return null;
  try {
    const url = new URL(value);
    const params = url.searchParams;
    if (url.protocol !== 'to.screencast.app:' || url.hostname !== 'sharing' ||
        url.pathname !== '/callback' || url.username || url.password || url.port || url.hash ||
        [...params.keys()].some((key) => !['code', 'state'].includes(key)) ||
        params.getAll('code').length !== 1 || params.getAll('state').length !== 1 ||
        !OPAQUE.test(params.get('code') || '') || params.get('state') !== expectedState) return null;
    return url.href;
  } catch { return null; }
}

export function mountSharing(document, window, request = window.fetch.bind(window)) {
  const ids = ['sharing-status', 'sharing-test', 'sharing-connect', 'sharing-open',
    'sharing-recovery', 'sharing-email', 'sharing-send', 'sharing-retry',
    'sharing-download', 'sharing-start-again'];
  const nodes = Object.fromEntries(ids.map((id) => [id, document.getElementById(id)]));
  if (Object.values(nodes).some((node) => !node)) return;
  const status = nodes['sharing-status'];
  const connect = nodes['sharing-connect'];
  const open = nodes['sharing-open'];
  const recovery = nodes['sharing-recovery'];
  const email = nodes['sharing-email'];
  const send = nodes['sharing-send'];
  const retry = nodes['sharing-retry'];
  const context = sharingContext(window.location.search);

  // Consume email credentials once, and remove them before any network request.
  const cleanURL = new URL(window.location.href);
  if (cleanURL.searchParams.has('restore')) {
    cleanURL.searchParams.delete('restore');
    window.history.replaceState(null, '', cleanURL.pathname + cleanURL.search);
  }
  let restore = context?.restore;
  let free = false;
  let paid = false;
  let recoveryAvailable = false;
  let busy = false;
  let generation = 0;
  const connecting = Boolean(context?.codeChallenge && context?.state);
  if (connecting) rememberPendingSharing(window, context);
  const restart = new URLSearchParams();
  if (connecting) {
    restart.set('code_challenge', context.codeChallenge);
    restart.set('state', context.state);
  }
  nodes['sharing-start-again'].href = `/connect-sharing.html${restart.size ? `?${restart}` : ''}`;

  function resetActions() {
    connect.hidden = true;
    open.hidden = true;
    open.removeAttribute('href');
    recovery.hidden = true;
    retry.hidden = true;
    nodes['sharing-download'].hidden = true;
    nodes['sharing-start-again'].hidden = true;
  }

  function renderSharing() {
    resetActions();
    send.disabled = false;
    if (free) {
      if (connecting) {
        connect.hidden = false;
        connect.disabled = false;
        connect.textContent = 'Connect sharing';
        status.textContent = 'Sharing is free. Connect this Mac without signing in. If you chose Upload, your video will upload when you return to Screencast.';
      } else {
        nodes['sharing-download'].hidden = false;
        status.textContent = 'To share for free, open Screencast and click the cloud icon next to a recording. If the app says “Connect purchase,” you can use that button too. No payment is needed.';
      }
    } else if (paid && connecting) {
      connect.hidden = false;
      connect.disabled = false;
      status.textContent = 'Your purchase is verified. Continue to sign in on this Mac. Recordings upload only when you choose Upload.';
    } else if (paid) {
      nodes['sharing-download'].hidden = false;
      status.textContent = 'Your purchase is verified. If a sign-in window is still open, close or cancel it, then choose Sign in from the Screencast menu.';
    } else if (recoveryAvailable) {
      recovery.hidden = false;
      status.textContent = 'Enter the email you used at checkout to sign in with your purchase.';
    } else {
      retry.hidden = false;
      status.textContent = 'Email sign-in is temporarily unavailable. Try again shortly or contact support@screencast.to.';
    }
  }

  async function api(path, body) {
    return request(path, {
      method: body === undefined ? 'GET' : 'POST', credentials: 'same-origin', cache: 'no-store',
      signal: AbortSignal.timeout(12000),
      ...(body === undefined ? {} : {
        headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
      }),
    });
  }

  async function checkSharing() {
    if (!context || busy) return;
    busy = true;
    const current = ++generation;
    resetActions();
    status.textContent = 'Checking sharing availability…';
    try {
      const response = await api('/api/sharing/status');
      if (!response.ok) throw new Error('unavailable');
      const payload = await response.json();
      if (current !== generation) return;
      if (typeof payload?.paid !== 'boolean' ||
          (payload.paid && !['live', 'test'].includes(payload.mode))) throw new Error('invalid status');
      free = payload.mode === 'free';
      paid = payload.paid;
      recoveryAvailable = !free && payload.recoveryAvailable === true;
      nodes['sharing-test'].hidden = payload.mode !== 'test';
      renderSharing();
    } catch {
      if (current !== generation) return;
      free = paid = recoveryAvailable = false;
      retry.hidden = false;
      status.textContent = 'We could not check sharing availability. Please try again.';
    } finally { if (current === generation) busy = false; }
  }

  async function authorize() {
    if (!context || !connecting || (!free && !paid) || busy) return;
    busy = true;
    const current = ++generation;
    connect.disabled = true;
    status.textContent = 'Connecting your Mac…';
    try {
      const response = await api('/api/sharing/authorize', {
        codeChallenge: context.codeChallenge, state: context.state,
      });
      if (!response.ok) throw new Error('unavailable');
      const payload = await response.json();
      const callback = sharingCallback(payload?.callbackURL, context.state);
      if (current !== generation) return;
      if (!callback) throw new Error('invalid callback');
      open.href = callback;
      open.hidden = false;
      connect.hidden = true;
      status.textContent = free
        ? 'Open Screencast to finish connecting. If you chose Upload, your video will upload and the link will be copied to your clipboard.'
        : 'Open Screencast to finish signing in. Nothing has been uploaded.';
    } catch {
      if (current !== generation) return;
      connect.disabled = false;
      status.textContent = free
        ? 'We could not connect this Mac. Try again, or reopen this page from Screencast.'
        : 'We could not complete sign-in. Try again, or reopen this page from Screencast.';
    } finally { if (current === generation) busy = false; }
  }

  async function sendRecovery(event) {
    event.preventDefault();
    if (!context || !recoveryAvailable || busy || !recovery.reportValidity()) return;
    const address = email.value.trim();
    if (!address || address.length > 254) return;
    busy = true;
    const current = ++generation;
    send.disabled = true;
    status.textContent = 'Requesting your sign-in link…';
    try {
      const response = await api('/api/sharing/restore', {
        email: address,
        ...(connecting ? { codeChallenge: context.codeChallenge, state: context.state } : {}),
      });
      if (current !== generation) return;
      if (response.status === 429) {
        status.textContent = 'Please wait a few minutes before requesting another sign-in link.';
      } else if (!response.ok) {
        status.textContent = 'Email sign-in is temporarily unavailable. Try again shortly or contact support@screencast.to.';
      } else {
        const payload = await response.json();
        if (current !== generation) return;
        if (payload?.sent !== true) throw new Error('invalid response');
        email.value = '';
        status.textContent = 'If that address matches an eligible purchase, a sign-in link is on its way. Check your inbox and spam folder.';
      }
    } catch {
      if (current !== generation) return;
      status.textContent = 'We could not request your sign-in link. Please try again.';
    } finally {
      if (current === generation) { busy = false; send.disabled = false; }
    }
  }

  async function initialize() {
    resetActions();
    if (!context) {
      status.textContent = 'This connection link is invalid. Click the cloud icon next to a recording in Screencast to try again.';
      return;
    }
    if (restore) {
      const token = restore;
      restore = null;
      busy = true;
      const current = ++generation;
      let restored = false;
      status.textContent = 'Verifying your sign-in link…';
      try {
        const response = await api('/api/sharing/restore/complete', { token });
        restored = response.ok && (await response.json())?.paid === true;
      } catch { /* An expired or unavailable link can be replaced without exposing its token. */ }
      if (current !== generation) return;
      busy = false;
      await checkSharing();
      if (!restored && !free) {
        nodes['sharing-start-again'].hidden = false;
        status.textContent = 'This sign-in link has expired, was already used, or could not be verified. Request a new link to try again.';
      }
      return;
    }
    await checkSharing();
  }

  connect.addEventListener('click', authorize);
  open.addEventListener('click', () => { clearPendingSharing(window); });
  recovery.addEventListener('submit', sendRecovery);
  retry.addEventListener('click', checkSharing);
  window.addEventListener('pagehide', () => { generation += 1; busy = false; });
  window.addEventListener('pageshow', (event) => {
    if (event.persisted) return checkSharing();
  });
  const ready = initialize();
  return { ready, reload: checkSharing };
}

if (typeof document !== 'undefined') mountSharing(document, window);
