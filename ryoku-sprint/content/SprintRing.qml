pragma ComponentBehavior: Bound
import QtQuick

// With no sprint, render the eight-sector identity in the supplied palette.
Canvas {
    id: ring
    required property color ink
    required property color track
    property int done: 0
    property int total: 0
    property bool motion: false
    width: height
    antialiasing: true

    readonly property bool hasSprint: total > 0
    readonly property int segments: hasSprint ? Math.min(20, total) : 8
    property real progress: hasSprint ? Math.min(1, Math.max(0, done / total)) : 0
    Behavior on progress {
        enabled: ring.motion && ring.hasSprint
        NumberAnimation {
            duration: 300
            easing.type: Easing.OutCubic
        }
    }
    onHasSprintChanged: requestPaint()
    onSegmentsChanged: requestPaint()
    onTrackChanged: requestPaint()
    onInkChanged: requestPaint()
    onProgressChanged: requestPaint()
    // Fill each wedge once so its translucent track has no darker outline.
    function sector(ctx, start, span, color) {
        const outer = width / 2;
        const inner = outer - width * (hasSprint ? .102 : .145);
        const corner = Math.min(width * (hasSprint ? .024 : .03), inner * span * .45);
        const a = corner / outer, b = corner / inner;
        const end = start + span;
        const sx = Math.cos(start), sy = Math.sin(start);
        const ex = Math.cos(end), ey = Math.sin(end);
        ctx.beginPath();
        ctx.arc(0, 0, outer, start + a, end - a, false);
        ctx.quadraticCurveTo(outer * ex, outer * ey, (outer - corner) * ex, (outer - corner) * ey);
        ctx.lineTo((inner + corner) * ex, (inner + corner) * ey);
        ctx.quadraticCurveTo(inner * ex, inner * ey, inner * Math.cos(end - b), inner * Math.sin(end - b));
        ctx.arc(0, 0, inner, end - b, start + b, true);
        ctx.quadraticCurveTo(inner * sx, inner * sy, (inner + corner) * sx, (inner + corner) * sy);
        ctx.lineTo((outer - corner) * sx, (outer - corner) * sy);
        ctx.quadraticCurveTo(outer * sx, outer * sy, outer * Math.cos(start + a), outer * Math.sin(start + a));
        ctx.closePath();
        ctx.fillStyle = color;
        ctx.fill();
    }
    onPaint: {
        const ctx = getContext("2d");
        const step = 2 * Math.PI / segments;
        const span = hasSprint ? step - Math.min(.115, step * .32) : 34 * Math.PI / 180;
        const filled = hasSprint ? progress * segments : 1;
        ctx.clearRect(0, 0, width, height);
        ctx.save();
        ctx.translate(width / 2, height / 2);
        for (let i = 0; i < segments; ++i) {
            const start = -Math.PI / 4 + i * step - span / 2;
            const part = filled - i;
            sector(ctx, start, span, part >= 1 ? ink : track);
            if (part > 0 && part < 1)
                sector(ctx, start, span * part, ink);
        }
        ctx.restore();
    }
}
