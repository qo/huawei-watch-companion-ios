import Foundation

// Huawei sport type (unsigned byte in the workout totals) to ActivityKind (Gadgetbridge
// HuaweiWorkoutGbParser.HuaweiActivityType, AGPL-3.0). Gadgetbridge has far more kinds than WorkoutRecord does, so
// every code without a close match maps to `.other`. The raw code is always kept in WorkoutRecord.huaweiSportType.
// Gadgetbridge maps an absent sport type (its -1 default, equal to code 255) to EXERCISE; here absent is `.other`.

public enum HuaweiSportType {
    public static func activityKind(for raw: Int?) -> ActivityKind {
        guard let raw else { return .other }
        switch raw {
        case 1, 5, 11: return .running          // RUNNING, INDOOR_RUN, TRAIL_RUN
        case 2, 13: return .walking             // WALKING, INDOOR_WALK
        case 3: return .cycling                 // CYCLING
        case 7, 141: return .indoorCycling      // INDOOR_CYCLE, SPINNING
        case 4, 14: return .hiking              // MOUNTAIN_HIKE, HIKING
        case 6: return .swimmingPool            // POOL_SWIM
        case 8: return .swimmingOpenWater       // OPEN_WATER_SWIM
        case 134: return .elliptical            // ELLIPTICAL_TRAINER
        case 135: return .indoorRowing          // ROWING_MACHINE
        case 200: return .rowing                // ROWING
        case 137: return .yoga                  // YOGA
        case 140: return .strength              // STRENGTH_TRAINING
        case 143, 145, 146: return .crossTraining // HIIT, CROSSFIT, FUNCTIONAL_TRAINING
        case 210: return .climbing              // ROCK_CLIMBING
        default: return .other
        }
    }

    /// Huawei JUMP_ROPING. Its stepCount is a jump count, not steps, so WorkoutRecord.steps is left empty for it.
    public static let jumpRoping = 21
}
