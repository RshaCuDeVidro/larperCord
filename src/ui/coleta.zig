//! A passada que lê as páginas das Configurações sem mostrar nada, para a busca delas
//! (ui/settings_busca.zig). Enquanto ela roda, o que teria efeito fora da página fica
//! parado: as marcas do QA e do Inspetor, as dicas, as listas abertas, as animações, as
//! imagens que seriam baixadas e as sondas que a página dispara ao abrir (Tesseract,
//! corretor, arquivos de mascote). O desenho vai para uma janela fora da tela, os cliques
//! não chegam e as ações vão para uma lista que é jogada fora.
pub var ativa: bool = false;
