import { onBeforeUnmount, ref } from 'vue';
import ConversationApi from 'dashboard/api/inbox/conversation';

const HEARTBEAT_MS = 5000;

export function useReplyLock() {
  const replyLockWarning = ref('');
  const checkingReplyLock = ref(false);
  let pending;
  let lastAttempt;

  const resetReplyLock = () => {
    pending = null;
    lastAttempt = null;
    replyLockWarning.value = '';
    checkingReplyLock.value = false;
  };

  const checkReplyLock = (conversationId, { heartbeat = false } = {}) => {
    if (!heartbeat) checkingReplyLock.value = true;
    if (pending) return pending;

    // Only edits renew the lease. An idle or closed tab stops holding it.
    const now = Date.now();
    if (heartbeat && lastAttempt != null && now - lastAttempt < HEARTBEAT_MS) {
      return false;
    }
    lastAttempt = now;

    const request = ConversationApi.claimReplyLock(conversationId)
      .then(
        () => '',
        error => (error.response?.status === 409 ? 'conflict' : 'unavailable')
      )
      .then(warning => {
        // A response for the previous conversation or reply mode is obsolete.
        if (pending !== request) return false;
        pending = null;
        checkingReplyLock.value = false;
        replyLockWarning.value = warning;
        return !warning;
      });
    pending = request;
    return request;
  };

  onBeforeUnmount(resetReplyLock);

  return {
    replyLockWarning,
    checkingReplyLock,
    checkReplyLock,
    resetReplyLock,
  };
}
