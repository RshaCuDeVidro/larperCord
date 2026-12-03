/* Nosso: o config.h que o configure do pacote geraria para este uso, só com o que os
   arquivos de src/ leem. Ponto flutuante, a FFT do OggVorbis (smallft, o padrão do
   pacote em ponto flutuante) e as funções sem atributo de visibilidade (ficam dentro
   do executável). */
#define FLOATING_POINT 1
#define USE_SMALLFT 1
#define EXPORT
