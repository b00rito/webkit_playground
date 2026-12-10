// Get scale() into the FTL, then break one speculation.
function scale(point, k) {
    return point.x * k + point.y;
}

noInline(scale);

let r = 0;

for (let i = 0; i < 100000; i++) {    // int32 only, one shape
    r = (r + scale({ x: i, y: 1 }, 3)) | 0;
}

print("ints:", r);

// y is a string now. The add's speculation fails
print("strings:", scale({ x: 2, y: "!" }, 3));

// EOF
