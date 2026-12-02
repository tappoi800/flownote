// FlowNote's C interface to Google's Ink Stroke Modeler
// (https://github.com/google/ink-stroke-modeler, Apache License 2.0).
//
// The modeler smooths raw stylus input and "catches up" to the latest raw input
// (stroke-end prediction) to hide latency. FlowNote draws the resulting points itself.
// Positions are in any consistent unit (FlowNote uses canvas units), times in seconds.

#ifndef FN_INK_H
#define FN_INK_H

#ifdef __cplusplus
extern "C" {
#endif

typedef struct FNInkModeler FNInkModeler;

typedef struct {
    float x;
    float y;
    double time;
} FNInkPoint;

typedef enum {
    FNInkPhaseDown = 0,
    FNInkPhaseMove = 1,
    FNInkPhaseUp = 2,
} FNInkPhase;

FNInkModeler *fn_ink_create(void);
void fn_ink_destroy(FNInkModeler *modeler);

/// Starts a new stroke. `units_per_point` converts the modeler's tuning (expressed in
/// screen points) into the caller's units, e.g. 1 / zoom for canvas units.
/// Returns 0 on success.
int fn_ink_begin(FNInkModeler *modeler, float units_per_point);

/// Feeds one raw input. Writes up to `capacity` newly modeled points to `out` and returns
/// how many were written, or -1 on error. These points are final: append them to the stroke.
int fn_ink_update(FNInkModeler *modeler, FNInkPhase phase, float x, float y, double time,
                  FNInkPoint *out, int capacity);

/// Writes the predicted continuation from the last modeled point to the latest raw input.
/// Not final: show it only until the next update. Returns the count, or -1 on error.
int fn_ink_predict(FNInkModeler *modeler, FNInkPoint *out, int capacity);

/// Saves the modeler's state; `fn_ink_restore` goes back to it, dropping the input fed since
/// (used to end a stroke before a hook written at its end, without modeling it again).
void fn_ink_save(FNInkModeler *modeler);
void fn_ink_restore(FNInkModeler *modeler);

#ifdef __cplusplus
}
#endif

#endif
