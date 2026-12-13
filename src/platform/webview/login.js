// A entrada por e-mail da janelinha do larperCord (platform/webview.zig). Roda só no
// documento de cima das páginas do discord.com, no começo do documento, antes de qualquer
// script dele: os ganchos ficam no lugar antes de o Discord guardar o XMLHttpRequest e o fetch.
// A entrada inteira (e-mail, senha, captcha, código de dois fatores) é a do próprio Discord.
// Daqui só saem, numa fila que o lado nativo esvazia (platform/webview_proto.zig confere tudo):
//   - a resposta dos pedidos de entrada (/api/v<N>/auth/login e /auth/mfa/…), que trazem o token;
//   - o Authorization dos pedidos à API (/api/v<N>/…), se algum sair antes de a janelinha fechar;
//   - cada troca de endereço do documento de cima (pushState, replaceState, voltar), com o que a
//     página guardou em localStorage.token: saiu da entrada, a janelinha fecha.
// E a página nunca abre o gateway do Discord (o WebSocket, mais abaixo).
// Não lê senha nem campo nenhum. Cada mensagem acorda o lado nativo, que pega na hora.
(() => {
  "use strict";
  if (window !== window.top || location.origin !== "https://discord.com") return;
  const cap = "__LARPER_CAP__";
  const fila = [];
  let tamanho = 0;
  // Quantos pedidos à API, trocas de rota e WebSockets barrados os ganchos viram (só números,
  // para o registro de depuração do lado nativo conferir que eles pegam o que o Discord faz).
  const vistos = { xhr: 0, fetch: 0, rotas: 0, ws_barrados: 0 };
  // O Discord apaga o window.localStorage depois de carregar: a referência fica guardada aqui.
  let ls = null;
  try { ls = window.localStorage; } catch (_) {}
  const acordar = () => {
    try { window.webkit.messageHandlers.larper.postMessage(1); } catch (_) {}
    try { window.chrome.webview.postMessage(1); } catch (_) {}
  };
  const por = (m) => {
    const s = JSON.stringify(m);
    if (fila.length >= 64 || tamanho + s.length > 90000) return;
    fila.push(s);
    tamanho += s.length;
    acordar();
  };
  const absoluta = (u) => {
    try { return new URL(u, location.href).href; } catch (_) { return null; }
  };
  const api = (u) => {
    try {
      const x = new URL(u, location.href);
      return x.origin === "https://discord.com" && /^\/api\/v\d{1,3}\/./.test(x.pathname);
    } catch (_) { return false; }
  };
  const entrada = (u) => {
    try {
      const x = new URL(u, location.href);
      return x.origin === "https://discord.com" && /^\/api\/v\d{1,3}\/auth\/(login|mfa\/[a-z_-]+)$/.test(x.pathname);
    } catch (_) { return false; }
  };
  const guardado = () => {
    try { return ls ? ls.getItem("token") : null; } catch (_) { return null; }
  };
  const rota = () => {
    vistos.rotas++;
    por({ k: "rota", path: location.pathname + location.search, guardado: guardado() });
  };

  // XMLHttpRequest: o endereço no open, o Authorization no setRequestHeader e, nos pedidos de
  // entrada, a resposta quando ela chega.
  const destino = new WeakMap();
  const abrir = XMLHttpRequest.prototype.open;
  const cabecalho = XMLHttpRequest.prototype.setRequestHeader;
  const mandar = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function (metodo, url) {
    const u = absoluta(String(url));
    if (u && api(u)) vistos.xhr++;
    destino.set(this, u);
    return abrir.apply(this, arguments);
  };
  XMLHttpRequest.prototype.setRequestHeader = function (nome, valor) {
    const u = destino.get(this);
    if (u && api(u) && String(nome).toLowerCase() === "authorization") por({ k: "cabecalho", url: u, valor: String(valor).slice(0, 300) });
    return cabecalho.apply(this, arguments);
  };
  XMLHttpRequest.prototype.send = function () {
    const u = destino.get(this);
    if (u && entrada(u)) {
      this.addEventListener("load", () => {
        let corpo = null;
        try {
          if (this.responseType === "" || this.responseType === "text") corpo = this.responseText;
          else if (this.responseType === "json") corpo = JSON.stringify(this.response);
        } catch (_) {}
        if (typeof corpo === "string" && corpo.length <= 32768) por({ k: "resposta", url: u, status: this.status, corpo });
      });
    }
    return mandar.apply(this, arguments);
  };

  // fetch: o mesmo, pela cópia da resposta (a página lê a dela normalmente).
  const buscar = window.fetch;
  window.fetch = function (alvo, init) {
    let u = null;
    try {
      u = absoluta(alvo instanceof Request ? alvo.url : String(alvo));
      if (u && api(u)) {
        vistos.fetch++;
        const h = new Headers((init && init.headers) || (alvo instanceof Request ? alvo.headers : undefined));
        const a = h.get("authorization");
        if (a) por({ k: "cabecalho", url: u, valor: a.slice(0, 300) });
      }
    } catch (_) {}
    const p = buscar.apply(this, arguments);
    if (u && entrada(u)) {
      p.then((r) => r.clone().text().then((corpo) => {
        if (corpo.length <= 32768) por({ k: "resposta", url: u, status: r.status, corpo });
      })).catch(() => {});
    }
    return p;
  };

  // WebSocket: só o do QR da página (remote-auth-gateway) abre (#62). O app do Discord vem
  // junto da página de entrada e, com o token novo na mão, conectaria no gateway e mandaria o
  // IDENTIFY antes de a janelinha fechar. O Discord renova o token de uma entrada nova no
  // primeiro IDENTIFY: quem levaria a renovação seria a página, e o token que o larperCord
  // pegou morreria segundos depois (o 4003 e o 401 do registro de quem relatou). Recusa como
  // uma porta barrada recusa: SecurityError na hora, sem nada sair para a rede.
  const Socket = window.WebSocket;
  if (typeof Socket === "function") {
    const permitido = (u) => {
      try {
        const x = new URL(u, location.href);
        return x.protocol === "wss:" && x.hostname === "remote-auth-gateway.discord.gg";
      } catch (_) { return false; }
    };
    const WebSocket = function WebSocket(url) {
      // Sem `new`, o de verdade já recusa (TypeError) sem abrir nada.
      if (!new.target) return Socket.apply(this, arguments);
      if (!permitido(String(url))) {
        vistos.ws_barrados++;
        throw new DOMException("Failed to construct 'WebSocket': blocked on the sign-in page.", "SecurityError");
      }
      return Reflect.construct(Socket, arguments, new.target);
    };
    // O `instanceof` e as constantes continuam os do WebSocket de verdade.
    WebSocket.prototype = Socket.prototype;
    for (const k of ["CONNECTING", "OPEN", "CLOSING", "CLOSED"]) {
      Object.defineProperty(WebSocket, k, { value: Socket[k], enumerable: true });
    }
    window.WebSocket = WebSocket;
  }

  // O endereço do documento de cima: o Discord troca de rota sem navegar (pushState) quando a
  // pessoa entra, e o lado nativo não vê isso.
  for (const nome of ["pushState", "replaceState"]) {
    const original = history[nome];
    history[nome] = function () {
      const r = original.apply(this, arguments);
      rota();
      return r;
    };
  }
  window.addEventListener("popstate", rota);

  Object.defineProperty(window, "__larper_take_" + cap, {
    // `agora`: o lado nativo viu o documento de cima numa rota do app e quer o estado já.
    value: (agora) => {
      if (window !== window.top || location.origin !== "https://discord.com") return null;
      if (agora) rota();
      if (!fila.length) return null;
      const out = fila.splice(0, fila.length).map((m) => cap + ":" + m).join("\n");
      tamanho = 0;
      return out;
    },
    writable: false,
    configurable: false,
    enumerable: false,
  });
  Object.defineProperty(window, "__larper_sonda_" + cap, {
    value: () => JSON.stringify(vistos),
    writable: false,
    configurable: false,
    enumerable: false,
  });
})();
