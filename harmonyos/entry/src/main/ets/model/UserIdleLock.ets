// Keeps a shared 2in1 host out of automatic sleep. With the display timed out
// (backlight off, which is where the power saving comes from) the machine would
// otherwise idle into sleep and drop the rendezvous connection;
// TIMEOUT_SCREENOFF_DISABLE_LOCK keeps that screen-off from locking.
//
// BACKGROUND_USER_IDLE only blocks automatic sleep. Lid close or the power menu
// still sleeps, which the system announces with the force-sleep common events,
// and the lock has to be dropped within one second.

import { BusinessError, commonEventManager, deviceInfo, runningLock } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const LOG_DOMAIN = 0x5253;
const TAG = 'RustDeskIdle';
const LOCK_NAME = 'rustdesk_user_idle';

export class UserIdleLock {
  private static lock: runningLock.RunningLock | undefined = undefined;
  private static subscriber: commonEventManager.CommonEventSubscriber | undefined = undefined;
  private static wanted: boolean = false;

  static hold(): void {
    UserIdleLock.wanted = true;
    if (deviceInfo.deviceType !== '2in1') {
      return;
    }
    UserIdleLock.subscribeForceSleep();
    UserIdleLock.apply();
  }

  static release(): void {
    UserIdleLock.wanted = false;
    UserIdleLock.drop();
  }

  private static apply(): void {
    if (!UserIdleLock.wanted) {
      return;
    }
    try {
      if (!runningLock.isSupported(runningLock.RunningLockType.BACKGROUND_USER_IDLE)) {
        hilog.info(LOG_DOMAIN, TAG, 'BACKGROUND_USER_IDLE not supported');
        return;
      }
      const lock = UserIdleLock.lock;
      if (lock === undefined) {
        runningLock.create(LOCK_NAME, runningLock.RunningLockType.BACKGROUND_USER_IDLE)
          .then((created: runningLock.RunningLock) => {
            UserIdleLock.lock = created;
            UserIdleLock.apply();
          })
          .catch((e: BusinessError) => {
            hilog.warn(LOG_DOMAIN, TAG, 'create running lock failed: %{public}s', `${e}`);
          });
        return;
      }
      if (!lock.isHolding()) {
        // -1 holds until unhold(), unlike the 0/timeout forms that expire.
        lock.hold(-1);
        hilog.info(LOG_DOMAIN, TAG, 'user idle lock held');
      }
    } catch (e) {
      hilog.warn(LOG_DOMAIN, TAG, 'hold running lock failed: %{public}s', `${e}`);
    }
  }

  private static drop(): void {
    const lock = UserIdleLock.lock;
    if (lock === undefined) {
      return;
    }
    try {
      if (lock.isHolding()) {
        lock.unhold();
        hilog.info(LOG_DOMAIN, TAG, 'user idle lock released');
      }
    } catch (e) {
      hilog.warn(LOG_DOMAIN, TAG, 'unhold running lock failed: %{public}s', `${e}`);
    }
  }

  private static subscribeForceSleep(): void {
    if (UserIdleLock.subscriber !== undefined) {
      return;
    }
    try {
      const subscriber = commonEventManager.createSubscriberSync({
        events: [
          commonEventManager.Support.COMMON_EVENT_ENTER_FORCE_SLEEP,
          commonEventManager.Support.COMMON_EVENT_EXIT_FORCE_SLEEP
        ]
      });
      commonEventManager.subscribe(subscriber,
        (err: BusinessError, data: commonEventManager.CommonEventData) => {
          if (err) {
            hilog.warn(LOG_DOMAIN, TAG, 'force sleep event failed: %{public}s', `${err}`);
            return;
          }
          if (data.event === commonEventManager.Support.COMMON_EVENT_ENTER_FORCE_SLEEP) {
            UserIdleLock.drop();
          } else if (data.event === commonEventManager.Support.COMMON_EVENT_EXIT_FORCE_SLEEP) {
            UserIdleLock.apply();
          }
        });
      UserIdleLock.subscriber = subscriber;
    } catch (e) {
      hilog.warn(LOG_DOMAIN, TAG, 'subscribe force sleep failed: %{public}s', `${e}`);
    }
  }
}
