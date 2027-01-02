import { scopeFor, purgeOfflineReplies } from '../offlineQueue';
import { setBrowserAlerts } from '../offlinePush';
import { sendRegistrationToServer } from 'dashboard/helper/pushHelper';

vi.mock('dashboard/helper/pushHelper', () => ({
  sendRegistrationToServer: vi.fn(),
}));
describe('offline scope and browser registration', () => {
  afterEach(() => vi.unstubAllGlobals());
  it('never reuses the same scope after a tenant, user or device change', () => {
    const values = [
      [1, 2, 'x'],
      [2, 2, 'x'],
      [1, 3, 'x'],
      [1, 2, 'y'],
    ].map(([a, b, id]) => scopeFor(a, b, { id }));
    expect(new Set(values).size).toBe(4);
  });
  it('removes the encrypted queue on logout', () => {
    const deleteDatabase = vi.fn();
    vi.stubGlobal('indexedDB', { deleteDatabase });
    purgeOfflineReplies();
    expect(deleteDatabase).toHaveBeenCalledWith('chartwebprem-replies-v1');
  });
  it('uses the worker and the existing authenticated push endpoint', async () => {
    const unsubscribe = vi.fn().mockResolvedValue(true);
    const subscription = { unsubscribe };
    const register = vi.fn().mockResolvedValue({
      active: true,
      pushManager: { getSubscription: async () => subscription },
    });
    vi.stubGlobal('navigator', { serviceWorker: { register } });
    vi.stubGlobal('Notification', { requestPermission: async () => 'granted' });
    vi.stubGlobal('PushManager', {});
    vi.stubGlobal('chatwootConfig', { vapidPublicKey: 'public' });
    sendRegistrationToServer.mockResolvedValueOnce({ status: 200 });
    await setBrowserAlerts(true);
    expect(register).toHaveBeenCalledWith('/sw.js');
    expect(sendRegistrationToServer).toHaveBeenCalledWith(subscription);
    await setBrowserAlerts(false);
    expect(unsubscribe).toHaveBeenCalled();
  });
});
