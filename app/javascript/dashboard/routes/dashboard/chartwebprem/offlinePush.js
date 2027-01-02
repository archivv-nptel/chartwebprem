import { sendRegistrationToServer } from 'dashboard/helper/pushHelper';

export async function setBrowserAlerts(enabled) {
  if (!navigator.serviceWorker || !window.PushManager || !window.Notification)
    throw new Error('Push unsupported');
  if (enabled && (await Notification.requestPermission()) !== 'granted')
    throw new Error('Permission denied');
  const registration = await navigator.serviceWorker.register('/sw.js');
  if (!registration.active) await navigator.serviceWorker.ready;
  const previous = await registration.pushManager.getSubscription();
  if (!enabled) {
    if (previous && !(await previous.unsubscribe()))
      throw new Error('Subscription still active');
    return;
  }
  const applicationServerKey = window.chatwootConfig?.vapidPublicKey;
  if (!applicationServerKey) throw new Error('Missing push configuration');
  const subscription =
    previous ||
    (await registration.pushManager.subscribe({
      userVisibleOnly: true,
      applicationServerKey,
    }));
  try {
    const response = await sendRegistrationToServer(subscription);
    if (!response) throw new Error('Sign in again');
  } catch (error) {
    if (!previous) await subscription.unsubscribe();
    throw error;
  }
}
