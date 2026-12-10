// The bytecode JSC generates for a small function.
function scale(point, k) {
    return point.x * k + point.y;
}

noInline(scale);
print(scale({ x: 2, y: 3 }, 10));

// EOF
