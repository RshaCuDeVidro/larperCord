// A página do captcha da janelinha do larperCord (platform/webview.zig). Roda só no
// documento de cima da nossa página local, antes de tudo. Monta o hCaptcha com a chave
// do site e o rqdata que o Discord mandou, e guarda o resultado para o lado nativo pegar
// (ele chama a função de nome sorteado só neste documento). O token da conta nunca está aqui.
(() => {
  "use strict";
  const PAGINA = "https://discord.com/channels/@me";
  if (window !== window.top || location.href !== PAGINA) return;
  const cfg = __LARPER_CFG__;
  let pendente = null;
  let enviado = false;
  const enviar = (tipo, valor) => {
    if (enviado) return;
    enviado = true;
    pendente = cfg.cap + ":" + tipo + ":" + (valor || "");
    // Só acorda o lado nativo: ele pega o resultado pela pergunta ao quadro principal.
    try { window.webkit.messageHandlers.larper.postMessage(1); } catch (_) {}
    try { window.chrome.webview.postMessage(1); } catch (_) {}
  };
  Object.defineProperty(window, "__larper_take_" + cfg.cap, {
    value: () => {
      if (window !== window.top || location.href !== PAGINA) return null;
      const v = pendente;
      pendente = null;
      return v;
    },
    writable: false,
    configurable: false,
    enumerable: false,
  });
  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape") enviar("cancel");
  });
  document.addEventListener("DOMContentLoaded", () => {
    if (cfg.escuro) document.documentElement.classList.add("escuro");
    const status = document.getElementById("status");
    const botao = document.getElementById("botao");
    const dizer = (texto, erro) => {
      status.textContent = texto || "";
      status.classList.toggle("erro", !!erro);
    };
    const falhou = () => {
      dizer(cfg.textos.falhou, true);
      botao.hidden = true;
      enviar("error");
    };
    dizer(cfg.textos.carregando);
    window.__larperHcaptcha = () => {
      try {
        const h = window.hcaptcha;
        const id = h.render("captcha", {
          sitekey: cfg.sitekey,
          theme: cfg.escuro ? "dark" : "light",
          size: cfg.invisivel ? "invisible" : (window.innerWidth < 330 ? "compact" : "normal"),
          callback: (valor) => {
            if (typeof valor !== "string" || valor.length < 1 || valor.length > 8192 || !/^[\x21\x23-\x5b\x5d-\x7e]+$/.test(valor)) return falhou();
            dizer(cfg.textos.pronto);
            botao.hidden = true;
            enviar("ok", valor);
          },
          "expired-callback": () => enviar("expired"),
          "chalexpired-callback": () => enviar("expired"),
          "error-callback": falhou,
        });
        if (cfg.rqdata) h.setData(id, { rqdata: cfg.rqdata });
        dizer(cfg.textos.instrucao);
        if (cfg.invisivel) {
          // O invisível só aparece quando é chamado: um clique da pessoa (e de novo, se fechar).
          botao.textContent = cfg.textos.botao;
          botao.hidden = false;
          botao.addEventListener("click", () => {
            try {
              if (cfg.rqdata) h.setData(id, { rqdata: cfg.rqdata });
              h.execute(id);
            } catch (_) {
              falhou();
            }
          });
          botao.focus();
        }
      } catch (_) {
        falhou();
      }
    };
    const s = document.createElement("script");
    s.src = "https://js.hcaptcha.com/1/api.js?onload=__larperHcaptcha&render=explicit&recaptchacompat=off";
    s.async = true;
    s.onerror = falhou;
    document.head.appendChild(s);
  }, { once: true });
})();
