import { UIAbility } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { call } from '../pages/Core';

export default class EntryAbility extends UIAbility {
  async onWindowStageCreate(stage: window.WindowStage): Promise<void> {
    try {
      const main = await stage.getMainWindow();
      await main.setWindowLayoutFullScreen(false);
    } catch {
      // The system may already have provided a constrained window.
    }
    try {
      await stage.loadContent('pages/Index');
    } catch {
      console.error('FlowLens 无法加载主界面');
    }
  }

  onDestroy(): void {
    call<void>('stop').catch(() => {});
  }
}
