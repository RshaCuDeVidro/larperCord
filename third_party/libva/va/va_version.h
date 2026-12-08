/* Gerado aqui (o build do libva gera o dele): só a versão da API destes
 * cabeçalhos, a 2.22.0 do libva (VA-API 1.22.0). */
#pragma once
#define VA_MAJOR_VERSION 1
#define VA_MINOR_VERSION 22
#define VA_MICRO_VERSION 0
#define VA_VERSION 1.22.0
#define VA_VERSION_S "1.22.0"
#define VA_VERSION_HEX ((VA_MAJOR_VERSION << 24) | (VA_MINOR_VERSION << 16) | (VA_MICRO_VERSION << 8))
#define VA_CHECK_VERSION(major, minor, micro) (VA_MAJOR_VERSION > (major) || (VA_MAJOR_VERSION == (major) && VA_MINOR_VERSION > (minor)) || (VA_MAJOR_VERSION == (major) && VA_MINOR_VERSION == (minor) && VA_MICRO_VERSION >= (micro)))
