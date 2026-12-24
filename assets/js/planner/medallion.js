export const medallionRadius = 1470;
export const rimWidth = 53;
// Half-extents of the painted frame, including the six mounts and socket rims.
export const medallionBounds = { x: 1600, y: 1820 };

// The export's flavour text, typeset in the open space of each illustration.
// Positions use the same world coordinates as the centred ascendancy nodes.
const inscriptions = {
  Druid1: [0, 1000, "There are many paths to achieve", "your goals... and you see them all."],
  Druid2: [0, -1010, "Wraeclast has suffered for too long.", "You are vengeance incarnate."],
  Duelist1: [0, -1040, "You've travelled far and wide to hone your craft.", "In your hands, all the world is a weapon."],
  Duelist2: [740, 235, "You will deliver the", "righteous justice this cruel", "world did not afford you."],
  Huntress1: [170, -1080, "You became a weapon of war so that", "others could live in peace."],
  Huntress2: [265, -1050, "You were chosen by the Sacred Wisps", "to enact the Spirit's will."],
  Huntress3: [0, -1040, "Corruption cost you your home,", "but taught you so much more..."],
  Mercenary1: [0, -1050, "Countless wars have left you with skills", "somewhat resembling a decent officer..."],
  Mercenary2: [0, -1060, "There's something very wrong with this", "world... and you're going to fix it."],
  Mercenary3: [0, -1120, "The more you embrace virtue gems,", "the more power they offer..."],
  Monk1: [0, 1020, "They made you a human weapon...", "but that strength has set you free."],
  Monk2: [0, 1000, "True strength lies within.", "One must only focus... and believe."],
  Monk3: [-215, 890, "The truth of your faith threatens", "to break your very soul... but in that", "struggle lies power beyond belief."],
  Ranger1: [0, -1040, "A woman can change the world with a", "single well-placed arrow."],
  Ranger3: [160, -1060, "There are venoms and virtues aplenty", "in the wilds, if you know where to look."],
  Shadow1: [-400, 835, "The Silent Brotherhood taught", "you the fine art of murder.", "Prospero shall have the", "souls you owe."],
  Shadow2: [-200, 580, "Wraeclast holds many secrets,", "begging to be stolen."],
  Sorceress1: [0, 985, "The rumble of thunder heralds your", "approach. Woe to those that draw your ire."],
  Sorceress2: [0, 1110, "The tapestry of time is yours to weave,", "an element you alone may master."],
  Sorceress3: [0, 1000, "By your command, they will earn", "redemption... one duty at a time."],
  Warrior1: [170, -1020, "Incredible might has always laid", "buried within you. Now is the time to rise."],
  Warrior2: [0, -1040, "Your home has been threatened.", "A good man must be roused to war."],
  Warrior3: [70, -1040, "You hunger for power, and by force", "of arms, you will take it."],
  Witch1: [0, 1000, "You seek power at any cost...", "and there is no price too high to pay."],
  Witch2: [0, 1000, "Your search for power took you", "on a journey inwards."],
  Witch3: [0, 1000, "Death is your domain, your flesh", "merely a material to be mastered."],
  Witch3b: [0, 1020, "The Well of Souls is yours to command."],
};

export function illustrationPath(ascendancy) {
  const slug = ascendancy.name.toLowerCase().replaceAll(" ", "-");
  return `/images/yap/ascendancies/${encodeURIComponent(slug)}.webp`;
}

export function rosettePath(name) {
  return `/images/yap/rosettes/${encodeURIComponent(name.toLowerCase())}.webp`;
}

function inscription(ctx, [x, y, ...lines], colors, scale) {
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  ctx.font = `italic ${Math.max(74, 12 / scale)}px Spectral, serif`;
  ctx.shadowColor = colors["map-ground"];
  ctx.shadowBlur = 5;
  ctx.lineWidth = 9;
  ctx.lineJoin = "round";
  ctx.strokeStyle = colors.scrim;
  ctx.fillStyle = colors["path-core"];
  const width = Math.min(1630, 2 * (Math.sqrt(1410 ** 2 - (Math.abs(y) + 95) ** 2) - Math.abs(x)));
  for (const [i, line] of lines.entries()) {
    const row = y + (i - (lines.length - 1) / 2) * 90;
    ctx.strokeText(line, x, row, width);
    ctx.fillText(line, x, row, width);
  }
}

// The same cast leaf and lozenge repeat around the frame. Construct the
// engraving once in world space so panning and zooming only transform it.
let engraving;
function engrave() {
  const leaves = new Path2D();
  const studs = new Path2D();
  const leaf = new Path2D("M -63 0 Q -25 -3 -12 -11 Q -19 0 -49 0 Q -19 0 -12 11 Q -25 3 -63 0 Z");
  const stud = new Path2D("M -13 0 L 0 -9 L 13 0 L 0 9 Z");
  for (let angle = 0; angle < 360; angle += 5) {
    const position = new DOMMatrix().rotate(angle).translate(0, -medallionRadius);
    leaves.addPath(leaf, position);
    leaves.addPath(leaf, position.scale(-1, 1));
    studs.addPath(stud, position);
  }
  return { leaves, studs };
}

function metalBand(ctx, colors, layers) {
  for (const [width, token] of layers) {
    ctx.strokeStyle = colors[token];
    ctx.lineWidth = width;
    ctx.stroke();
  }
}

function paintRim(ctx, colors, size) {
  ctx.beginPath();
  ctx.arc(0, 0, medallionRadius, 0, Math.PI * 2);
  metalBand(ctx, colors, [
    [rimWidth, "map-ground"],
    [46, "medallion-relief"],
    [41, "medallion-metal"],
    [36, "map-ground"],
    [30, "medallion-edge"],
    [26, "medallion-recess"],
  ]);
  if (size < 150) return;
  engraving ??= engrave();
  ctx.fillStyle = colors["medallion-relief"];
  ctx.fill(engraving.leaves);
  ctx.strokeStyle = colors["medallion-metal"];
  ctx.lineWidth = 2;
  ctx.stroke(engraving.leaves);
  ctx.fillStyle = colors["medallion-metal"];
  ctx.fill(engraving.studs);
  ctx.strokeStyle = colors["medallion-edge"];
  ctx.stroke(engraving.studs);
}

function paintGate(ctx, colors, gate, active, scale, rosette) {
  if (!gate.ring) return;
  const {
    center: [x, y],
    radius,
  } = gate.ring;
  ctx.beginPath();
  ctx.arc(x, y, radius, 0, Math.PI * 2);
  ctx.fillStyle = colors["map-ground"];
  ctx.fill();
  if (radius * scale >= 14 && rosette?.naturalWidth) {
    // Rotate around the emblem's centre, keeping it clear of the raised clasp.
    const half = radius - 15;
    const cx = x + (x - gate.x) * 0.09;
    const cy = y + (y - gate.y) * 0.09;
    ctx.save();
    ctx.clip();
    ctx.translate(cx, cy);
    ctx.rotate(gate.startAngle);
    ctx.globalAlpha *= active ? 0.76 : 0.42;
    ctx.drawImage(rosette, -half, -half, half * 2, half * 2);
    ctx.restore();
  }
  metalBand(ctx, colors, [
    [58, "map-ground"],
    [49, "medallion-relief"],
    [45, "medallion-recess"],
    [38, "medallion-metal"],
    [30, "medallion-relief"],
    [26, "medallion-recess"],
    [19, "map-ground"],
    [10, active ? "medallion-inlay" : "path-idle"],
  ]);
}

// Seat the two starter passives over the outgoing lines, then let the
// normal socket rendering handle their icons and interaction states.
export function paintStarterRim(ctx, hit, colors) {
  const { x, y, r } = hit;
  ctx.beginPath();
  ctx.arc(x, y, r * 1.2, 0, Math.PI * 2);
  ctx.fillStyle = colors["map-ground"];
  ctx.fill();
  metalBand(ctx, colors, [
    [r * 0.39, "map-ground"],
    [r * 0.26, "medallion-relief"],
    [r * 0.17, "medallion-recess"],
    [r * 0.12, "medallion-metal"],
  ]);
}

export function paintMedallion(map, colors) {
  const { ctx, camera, marks, ascendancy, portrait, illustration } = map;
  const { x, y } = camera.position({ x: 0, y: 0 });
  const r = medallionRadius;
  const width = medallionBounds.x * camera.scale;
  const height = medallionBounds.y * camera.scale;
  if (x + width < 0 || y + height < 0 || x - width > camera.width || y - height > camera.height) return;

  ctx.save();
  ctx.translate(x, y);
  ctx.scale(camera.scale, camera.scale);
  ctx.beginPath();
  ctx.arc(0, 0, r, 0, 2 * Math.PI);
  ctx.fillStyle = colors["map-ground"];
  ctx.fill();
  ctx.save();
  ctx.clip();
  const image = illustration?.naturalWidth ? illustration : portrait;
  if (image?.naturalWidth) {
    ctx.globalAlpha = marks ? 0.3 : ascendancy ? 0.92 : 0.77;
    const side = Math.min(image.naturalWidth, image.naturalHeight);
    ctx.drawImage(image, (image.naturalWidth - side) / 2, (image.naturalHeight - side) / 2, side, side, -r, -r, 2 * r, 2 * r);
  }
  ctx.globalAlpha = 1;
  const shade = ctx.createRadialGradient(0, 0, 0.49 * r, 0, 0, r);
  shade.addColorStop(0, colors.clear);
  shade.addColorStop(0.65, colors["map-shade"]);
  shade.addColorStop(1, colors.scrim);
  ctx.fillStyle = shade;
  ctx.fill();
  if (camera.scale >= 0.14 && !marks && inscriptions[ascendancy]) inscription(ctx, inscriptions[ascendancy], colors, camera.scale);
  ctx.restore();

  ctx.globalAlpha = marks ? 0.36 : 1;
  paintRim(ctx, colors, r * camera.scale);
  for (const gate of map.tree.gates) paintGate(ctx, colors, gate, map.active.has(gate.key), camera.scale, map.images[gate.startClass]);
  ctx.restore();
}

export function paintStart(ctx, hit, colors, active, clasp) {
  const { node, x, y, r } = hit;
  ctx.save();
  ctx.translate(x, y);
  if (node.classStartIndex && clasp?.naturalWidth) {
    ctx.rotate(node.startAngle);
    const width = r * 16;
    const height = (width * clasp.naturalHeight) / clasp.naturalWidth;
    ctx.drawImage(clasp, -width * 0.5, -height * 0.48, width, height);
    if (active) {
      // A warm facet inside the dark stone marks the selected start.
      const half = Math.max(1.25, r * 0.4);
      ctx.beginPath();
      ctx.moveTo(0, -half * 1.65);
      ctx.lineTo(half, 0);
      ctx.lineTo(0, half * 1.65);
      ctx.lineTo(-half, 0);
      ctx.closePath();
      ctx.shadowColor = colors["path-allocated"];
      ctx.shadowBlur = Math.min(7, half);
      const stone = ctx.createLinearGradient(-half * 0.7, -half, half * 0.55, half);
      stone.addColorStop(0, colors["path-core"]);
      stone.addColorStop(0.48, colors["path-allocated"]);
      stone.addColorStop(0.5, colors["medallion-inlay"]);
      stone.addColorStop(1, colors["path-allocated"]);
      ctx.fillStyle = stone;
      ctx.fill();
      ctx.lineWidth = Math.max(0.8, half * 0.12);
      ctx.strokeStyle = colors["path-core"];
      ctx.stroke();
    }
  } else {
    const side = Math.max(2, r * 1.28);
    ctx.rotate(Math.PI / 4);
    if (active) {
      ctx.shadowColor = colors["path-allocated"];
      ctx.shadowBlur = Math.min(8, side);
    }
    ctx.lineWidth = Math.max(1, side * 0.18);
    ctx.fillStyle = colors["map-ground"];
    ctx.fillRect(-side / 2, -side / 2, side, side);
    ctx.strokeStyle = colors[active ? "path-allocated" : "node-rim"];
    ctx.strokeRect(-side / 2, -side / 2, side, side);
  }
  ctx.restore();
}
