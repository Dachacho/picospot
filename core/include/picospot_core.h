#ifndef PICOSPOT_CORE_H
#define PICOSPOT_CORE_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct PicoSpotEngine PicoSpotEngine;

typedef enum {
    PICOSPOT_OK = 0,
    PICOSPOT_ERR_NULL_PTR = -1,
    PICOSPOT_ERR_INVALID_UTF8 = -2,
    PICOSPOT_ERR_NOT_CONNECTED = -3,
    PICOSPOT_ERR_CHANNEL_CLOSED = -4,
    PICOSPOT_ERR_INVALID_ARG = -5,
    PICOSPOT_ERR_INTERNAL = -99,
} PicoSpotResult;

typedef enum {
    PICOSPOT_CONN_DISCONNECTED = 0,
    PICOSPOT_CONN_CONNECTING = 1,
    PICOSPOT_CONN_CONNECTED = 2,
} PicoSpotConnectionState;

typedef enum {
    PICOSPOT_PLAYBACK_STOPPED = 0,
    PICOSPOT_PLAYBACK_LOADING = 1,
    PICOSPOT_PLAYBACK_PLAYING = 2,
    PICOSPOT_PLAYBACK_PAUSED = 3,
} PicoSpotPlaybackState;

typedef enum {
    PICOSPOT_REPEAT_OFF = 0,
    PICOSPOT_REPEAT_CONTEXT = 1,
    PICOSPOT_REPEAT_TRACK = 2,
} PicoSpotRepeatMode;

typedef enum {
    PICOSPOT_EVENT_CONNECTION_CHANGED = 1,
    PICOSPOT_EVENT_PLAYBACK_STATE = 2,
    PICOSPOT_EVENT_TRACK_CHANGED = 3,
    PICOSPOT_EVENT_POSITION_SYNC = 4,
    PICOSPOT_EVENT_VOLUME_CHANGED = 5,
    PICOSPOT_EVENT_MODES_CHANGED = 6,
    PICOSPOT_EVENT_ERROR = 7,
} PicoSpotEventKind;

typedef struct {
    const char *device_name;   /* UTF-8 Connect device name, e.g. "PicoSpot" (non-null) */
    const char *cache_dir;     /* Optional UTF-8 cache dir path, or NULL for no disk cache */
    uint16_t initial_volume;   /* 0..=65535 */
} PicoSpotConfig;

/*
 * Event payload passed to PicoSpotEventCallback.
 *
 * LIFETIME RULE: All `const char *` pointers in this struct are valid ONLY
 * during the synchronous execution of the callback. Swift MUST copy them
 * before dispatching asynchronously to the main queue.
 */
typedef struct {
    PicoSpotEventKind kind;

    PicoSpotConnectionState connection_state;
    PicoSpotPlaybackState playback_state;
    PicoSpotRepeatMode repeat_mode;
    bool shuffle;
    uint16_t volume;           /* 0..=65535 */

    uint32_t position_ms;
    uint32_t duration_ms;

    int32_t error_code;

    const char *track_uri;     /* Nullable UTF-8 */
    const char *title;         /* Nullable UTF-8 */
    const char *artist;        /* Nullable UTF-8 */
    const char *album;         /* Nullable UTF-8 */
    const char *artwork_url;   /* Nullable UTF-8 */
    const char *message;       /* Nullable UTF-8 (device_id on CONNECTED, or error detail) */
} PicoSpotEvent;

typedef void (*PicoSpotEventCallback)(const PicoSpotEvent *event, void *user_data);

/* Lifecycle */
PicoSpotEngine *picospot_create(
    const PicoSpotConfig *config,
    PicoSpotEventCallback callback,
    void *user_data
);
void picospot_destroy(PicoSpotEngine *engine);

/* Session / Auth */
PicoSpotResult picospot_connect_with_token(PicoSpotEngine *engine, const char *access_token);
PicoSpotResult picospot_disconnect(PicoSpotEngine *engine);

/* Playback & Connect Controls (non-blocking) */
PicoSpotResult picospot_play_uri(PicoSpotEngine *engine, const char *spotify_uri);
PicoSpotResult picospot_play(PicoSpotEngine *engine);
PicoSpotResult picospot_pause(PicoSpotEngine *engine);
PicoSpotResult picospot_play_pause(PicoSpotEngine *engine);
PicoSpotResult picospot_next(PicoSpotEngine *engine);
PicoSpotResult picospot_previous(PicoSpotEngine *engine);
PicoSpotResult picospot_seek(PicoSpotEngine *engine, uint32_t position_ms);
PicoSpotResult picospot_set_volume(PicoSpotEngine *engine, uint16_t volume);
PicoSpotResult picospot_set_shuffle(PicoSpotEngine *engine, bool enabled);
PicoSpotResult picospot_set_repeat(PicoSpotEngine *engine, PicoSpotRepeatMode mode);

#ifdef __cplusplus
}
#endif

#endif /* PICOSPOT_CORE_H */
