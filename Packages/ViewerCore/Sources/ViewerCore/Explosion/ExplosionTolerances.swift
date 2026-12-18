/// Heuristics for the exploded view. Distances are in world millimetres.
enum ExplosionTolerances {
    // Limit depth-buffer memory and partition large scenes before rasterizing.
    static let projectionCells: Float = 640
    static let projectionBudget: Float = 16_000_000
    static let depthToleranceInCells: Float = 0.01
    static let partitionTriangles = 1_500_000
    static let detailedTriangles = 3_000_000
    static let detailedParts = 192
    static let gapFraction: Float = 0.18 // fraction of the median part diagonal

    // Only rank best-effort exits. Clear slides and joints are unchanged.
    static let transversePenalty: Float = 100
    static let patchOffsetFraction: Float = 0.10
    static let peelSlope: Float = 0.5 // lateral retreat per unit of withdrawal

    // Refine promising angular intervals until the rim moves less than this.
    static let rimResolutionMM = 0.01
    static let refinementIntervals = 12

    // Require evidence around the entire circumference to reject partial arcs.
    static let sectorCount = 12
    static let allSectorsMask = (1 << sectorCount) - 1
    static let minimumRevolutions = 2.0
    static let relativeRadiusError: Float = 0.002
    static let relativeLeadError = 0.015

    static let threadEdgeAngles = 0.001...0.65 // radians
    static let minimumLeadRatio = 0.02 // lead divided by radius
    static let maximumLeadRatio = 3.0
    static let minimumThreadSpan = 0.8 // revolutions
    static let minimumThreadDepth: Float = 0.01 // fraction of outer radius
    static let minimumThreadAspect: Float = 0.75

    // Distinguish nominal bores and embedded fasteners from clearance holes.
    static let crossingSeparationMM: Float = 1e-5
    static let minimumEngagementMM: Float = 1e-4
    static let shoulderRadiusRatio: Float = 1.05
    static let socketRadiusError: Float = 0.01
    static let socketEndErrorMM: Float = 0.01

    // Separate the crest from the head and bound the helical clearance search.
    static let threadRadiusCells = 64
    static let crestRadiusRatio: Float = 1.001
    static let minimumSweepTravelMM: Float = 1e-5
    static let seatClearanceMM: Float = 0.01
    static let sweepResolutionMM: Float = 0.01
    static let sweepDivisions: Float = 256

    // Give early extractions more travel while keeping the endpoints fixed.
    static let progressExponent: Float = 0.64
}
