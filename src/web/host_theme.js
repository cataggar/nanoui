const owners = new WeakMap();
const properties = ["color-scheme", "--nanoui-background"];

export function createThemeHost(root) {
  const style = root?.style;
  let previous, applied, owner;
  return {
    attach(nextOwner) {
      if (!style) return;
      if (owners.has(style)) throw new Error("This themeRoot already belongs to a NanoUI host");
      owner = nextOwner;
      previous = properties.map(name => [name, style.getPropertyValue(name), style.getPropertyPriority(name)]);
      owners.set(style, owner);
    },
    apply(dark, r, g, b, alpha) {
      if (!style) return;
      const channels = [r, g, b].map(channel => Math.round(255 * Math.max(0, Math.min(1, channel))));
      if (applied) properties.forEach((name, index) => {
        const value = style.getPropertyValue(name);
        const priority = style.getPropertyPriority(name);
        if (value !== applied[index] || priority) previous[index] = [name, value, priority];
      });
      style.setProperty("color-scheme", dark ? "dark" : "light");
      style.setProperty("--nanoui-background", `rgba(${channels.join(", ")}, ${alpha})`);
      applied = properties.map(name => style.getPropertyValue(name));
    },
    destroy() {
      if (!style || owners.get(style) !== owner) return;
      owners.delete(style);
      if (applied) previous.forEach(([name, value, priority], index) => {
        if (style.getPropertyValue(name) === applied[index] && !style.getPropertyPriority(name)) {
          style.setProperty(name, value, priority);
        }
      });
    },
  };
}
