#include "fn_ink.h"

#include <algorithm>
#include <vector>

#include "ink_stroke_modeler/params.h"
#include "ink_stroke_modeler/stroke_modeler.h"
#include "ink_stroke_modeler/types.h"

using ink::stroke_model::Duration;
using ink::stroke_model::Input;
using ink::stroke_model::Result;
using ink::stroke_model::StrokeEndPredictorParams;
using ink::stroke_model::StrokeModeler;
using ink::stroke_model::StrokeModelParams;
using ink::stroke_model::Time;

struct FNInkModeler {
    StrokeModeler modeler;
    std::vector<Result> results;
};

namespace {

int Copy(const std::vector<Result> &results, FNInkPoint *out, int capacity) {
    const int count = std::min(static_cast<int>(results.size()), capacity);
    for (int i = 0; i < count; ++i) {
        out[i].x = results[i].position.x;
        out[i].y = results[i].position.y;
        out[i].time = results[i].time.Value();
    }
    return count;
}

}  // namespace

extern "C" {

FNInkModeler *fn_ink_create(void) { return new FNInkModeler(); }

void fn_ink_destroy(FNInkModeler *modeler) { delete modeler; }

int fn_ink_begin(FNInkModeler *modeler, float units_per_point) {
    // Values follow the library's README example, converted to screen points
    // (the README's speeds are in centimetres; ~52 pt per cm on iPad).
    StrokeModelParams params;
    params.wobble_smoother_params.timeout = Duration(0.04);
    params.wobble_smoother_params.speed_floor = 68.0f * units_per_point;
    params.wobble_smoother_params.speed_ceiling = 75.0f * units_per_point;
    params.position_modeler_params.spring_mass_constant = 11.0f / 32400;
    params.position_modeler_params.drag_constant = 72.0f;
    params.sampling_params.min_output_rate = 180;
    params.sampling_params.end_of_stroke_stopping_distance = 0.05f * units_per_point;
    params.sampling_params.end_of_stroke_max_iterations = 20;
    params.prediction_params = StrokeEndPredictorParams{};
    modeler->results.clear();
    return modeler->modeler.Reset(params).ok() ? 0 : -1;
}

int fn_ink_update(FNInkModeler *modeler, FNInkPhase phase, float x, float y, double time,
                  FNInkPoint *out, int capacity) {
    Input input;
    switch (phase) {
        case FNInkPhaseDown: input.event_type = Input::EventType::kDown; break;
        case FNInkPhaseMove: input.event_type = Input::EventType::kMove; break;
        case FNInkPhaseUp: input.event_type = Input::EventType::kUp; break;
    }
    input.position = {x, y};
    input.time = Time(time);
    modeler->results.clear();
    if (!modeler->modeler.Update(input, modeler->results).ok()) return -1;
    return Copy(modeler->results, out, capacity);
}

void fn_ink_save(FNInkModeler *modeler) { modeler->modeler.Save(); }

void fn_ink_restore(FNInkModeler *modeler) { modeler->modeler.Restore(); }

int fn_ink_predict(FNInkModeler *modeler, FNInkPoint *out, int capacity) {
    modeler->results.clear();
    if (!modeler->modeler.Predict(modeler->results).ok()) return -1;
    return Copy(modeler->results, out, capacity);
}

}  // extern "C"
