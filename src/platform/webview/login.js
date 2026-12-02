// A entrada por e-mail da janelinha do larperCord (platform/webview.zig). Roda só no
// documento de cima das páginas do discord.com, antes dos scripts delas. A entrada inteira
// (e-mail, senha, captcha, código de dois fatores) é a do próprio Discord; daqui só sai o
// token que a página usa no Authorization dos pedidos à API dela, depois que a pessoa entrou.
// Não lê senha, campo nem armazenamento: só o cabeçalho dos pedidos para /api/v<N>/.
(() => {
  "use strict";
  if (window !== window.top || location.origin !== "https://discord.com") return;
  const cap = "__LARPER_CAP__";
  let pendente = null;
  let enviado = false;
  const api = (u) => {
    try {
      const x = new URL(u, location.href);
      return x.origin === "https://discord.com" && /^\/api\/v\d{1,3}\/./.test(x.pathname);
    } catch (_) {
      return false;
    }
  };
  const pegar = (v) => {
    if (enviado || typeof v !== "string") return;
    v = v.trim();
    if (v.length < 50 || v.length > 200 || !/^[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)+$/.test(v)) return;
    enviado = true;
    pendente = cap + ":token:" + v;
  };
  Object.defineProperty(window, "__larper_take_" + cap, {
    value: () => {
      if (window !== window.top || location.origin !== "https://discord.com") return null;
      const v = pendente;
      pendente = null;
      return v;
    },
    writable: false,
    configurable: false,
    enumerable: false,
  });
  const destino = new WeakMap();
  const abrir = XMLHttpRequest.prototype.open;
  const cabecalho = XMLHttpRequest.prototype.setRequestHeader;
  XMLHttpRequest.prototype.open = function (metodo, url) {
    destino.set(this, api(url));
    return abrir.apply(this, arguments);
  };
  XMLHttpRequest.prototype.setRequestHeader = function (nome, valor) {
    if (destino.get(this) && String(nome).toLowerCase() === "authorization") pegar(valor);
    return cabecalho.apply(this, arguments);
  };
  const buscar = window.fetch;
  window.fetch = function (entrada, init) {
    try {
      const url = entrada instanceof Request ? entrada.url : String(entrada);
      if (api(url)) {
        const h = new Headers((init && init.headers) || (entrada instanceof Request ? entrada.headers : undefined));
        pegar(h.get("authorization"));
      }
    } catch (_) {}
    return buscar.apply(this, arguments);
  };
})();
