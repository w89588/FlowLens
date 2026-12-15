{{flutter_js}}
{{flutter_build_config}}

(() => {
  const stage = document.getElementById('stage');
  const progress = document.getElementById('progress');
  const hint = document.getElementById('hint');
  let failed = false;
  function update(value, text) {
    if (failed) return;
    progress.value = value;
    stage.textContent = text;
  }
  function fail(error) {
    if (failed || !stage.isConnected) return;
    failed = true;
    console.error('FlowLens startup failed', error);
    progress.hidden = true;
    stage.textContent = '工作台加载失败';
    hint.textContent = '请检查 NAS 连接和飞牛登录状态，重新加载。如仍失败，请查看浏览器控制台。';
  }
  function resourceError(event) {
    if (event.target?.tagName === 'SCRIPT') fail(event.target.src);
  }
  window.addEventListener('error', resourceError, true);
  window.addEventListener('unhandledrejection', event => fail(event.reason));
  update(1, '正在加载工作台和渲染引擎…');
  _flutter.loader.load({
    config: {canvasKitBaseUrl: new URL('canvaskit/', document.baseURI).href},
    onEntrypointLoaded: async initializer => {
      try {
        update(2, '正在初始化渲染引擎…');
        const engine = await initializer.initializeEngine();
        update(3, '正在加载字体和界面…');
        await engine.runApp();
        document.getElementById('loading')?.remove();
        window.removeEventListener('error', resourceError, true);
      } catch (error) { fail(error); }
    }
  }).catch(fail);
})();
