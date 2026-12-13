// One-time host permissions (manual_settings, PC/2in1).
//
// CUSTOM_SCREEN_RECORDING (API 22) removes the per-capture privacy dialog;
// CONTROL_DEVICE (API 26) removes the input-injection consent dialog. Both are
// restricted ACL permissions: the signing profile must carry them, and the
// user turns them on once under Settings > Privacy & security.

import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const LOG_DOMAIN = 0x5253;
const TAG = 'RustDeskPerms';

// These names are absent from the public Permissions union in the SDK's d.ts,
// so they are asserted to the type the AccessToken APIs accept.
export const PERM_SCREEN_RECORDING = 'ohos.permission.CUSTOM_SCREEN_RECORDING' as Permissions;
export const PERM_CONTROL_DEVICE = 'ohos.permission.CONTROL_DEVICE' as Permissions;

export class OhosPermissions {
  static isGranted(permission: Permissions): boolean {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const status = abilityAccessCtrl.createAtManager()
        .checkAccessTokenSync(info.appInfo.accessTokenId, permission);
      return status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (e) {
      hilog.warn(LOG_DOMAIN, TAG, 'check permission failed: %{public}s', `${e}`);
      return false;
    }
  }

  // Opens the app's permission settings page. `GRANTED` means the permission
  // was already on (no page shown); `OPENED` means the user accepted the jump.
  static openSetting(context: common.UIAbilityContext, permission: Permissions): Promise<boolean> {
    return abilityAccessCtrl.createAtManager()
      .openPermissionOnSetting(context, permission)
      .then((result: abilityAccessCtrl.SelectedResult) => {
        return result === abilityAccessCtrl.SelectedResult.GRANTED
          || result === abilityAccessCtrl.SelectedResult.OPENED;
      })
      .catch((e: BusinessError) => {
        hilog.warn(LOG_DOMAIN, TAG, 'open permission setting failed: %{public}s', `${e}`);
        return false;
      });
  }
}
