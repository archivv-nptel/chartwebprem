import { flushPromises, mount } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import Panel from '../operations/R21-F24.vue';

vi.mock('dashboard/api/auth', () => ({
  default: { getAuthData: () => ({ 'access-token': 'session' }) },
}));

function readBytes(blob) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(reader.result);
    reader.onerror = () => reject(reader.error);
    reader.readAsArrayBuffer(blob);
  });
}

describe('PDF download through the dashboard request client', () => {
  afterEach(() => {
    vi.restoreAllMocks();
    vi.unstubAllGlobals();
  });

  it('downloads the original bytes for a ready export and releases its URL', async () => {
    const board = {
      snapshot: { proof: 'signed', digest: 'abc' },
      items: [{ id: 'ref', payload: { phase: 'ready' } }],
    };
    const bytes = new Uint8Array([37, 80, 68, 70, 45, 255, 0, 128]);
    const send = vi
      .fn()
      .mockResolvedValueOnce(Response.json(board))
      .mockResolvedValueOnce(
        new Response(bytes, { headers: { 'Content-Type': 'application/pdf' } })
      );
    vi.stubGlobal('fetch', send);
    const create = vi.fn(() => 'blob:report');
    const revoke = vi.fn();
    vi.stubGlobal(
      'URL',
      class extends URL {
        static createObjectURL = create;

        static revokeObjectURL = revoke;
      }
    );
    const click = vi
      .spyOn(HTMLAnchorElement.prototype, 'click')
      .mockImplementation(() => {});
    const panel = mount(Panel, { props: { accountId: 18 } });
    try {
      await flushPromises();
      await panel.get('article button').trigger('click');
      await flushPromises();
      expect(send).toHaveBeenLastCalledWith(
        '/api/v2/chartwebprem/pdf-export/exports/ref/download?account_id=18&page=1',
        expect.objectContaining({
          cache: 'no-store',
          headers: expect.objectContaining({
            Accept: 'application/pdf',
            'access-token': 'session',
          }),
        })
      );
      expect(create).toHaveBeenCalledOnce();
      expect(new Uint8Array(await readBytes(create.mock.calls[0][0]))).toEqual(
        bytes
      );
      expect(click).toHaveBeenCalledOnce();
      expect(click.mock.contexts[0].download).toBe('report-ref.pdf');
    } finally {
      panel.unmount();
    }
    expect(revoke).toHaveBeenCalledWith('blob:report');
  });

  it('preserves authorization errors for binary requests', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn().mockResolvedValue(new Response(null, { status: 403 }))
    );
    await expect(
      configurationRequest({
        accountId: 18,
        path: 'pdf-export/exports/ref/download',
        pdf: true,
      })
    ).rejects.toMatchObject({ status: 403 });
  });
});
