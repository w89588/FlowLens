{{flutter_js}}
{{flutter_build_config}}
_flutter.loader.load({
  config: {canvasKitBaseUrl: "/app/flowlens/canvaskit/"},
  onEntrypointLoaded: async initializer => {
    const engine = await initializer.initializeEngine();
    await engine.runApp();
    document.getElementById("loading")?.remove();
  }
});
