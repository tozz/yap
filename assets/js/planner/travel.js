import { attributes, hasWisdom, replaceAllocations } from "./allocations.js";

// The default is a browser preference, independent of the choices saved in
// a build. A milestone or a refund can temporarily hide the extra effects.
export function bindTravel(editor, refresh) {
  const { tree, map, $, on } = editor;
  const field = $("attribute");
  const wrapper = field.closest(".form-element");
  const normal = [...field.children].filter((option) => attributes.includes(option.value));
  const extras = Object.keys(tree.choices?.wisdom?.effects ?? {});
  const keys = [...attributes, ...extras];
  const storageKey = `yap:travel:1:${editor.plan.id}`;
  let wisdom;
  let preferred = tree.defaultAttribute;
  try {
    const saved = !editor.shared && window.localStorage.getItem(storageKey);
    if (keys.includes(saved)) preferred = saved;
  } catch {
    // Signed-in builds can still be edited with browser storage disabled.
  }

  function value() {
    return wisdom || attributes.includes(preferred) ? preferred : tree.defaultAttribute;
  }

  function select(key) {
    if (editor.readOnly || !keys.includes(key) || (!wisdom && extras.includes(key)) || key === preferred) return;
    preferred = key;
    refresh();
    try {
      window.localStorage.setItem(storageKey, key);
    } catch {
      // The preference still applies while this editor is open.
    }
  }

  function updateOptions(enabled) {
    wisdom = enabled;
    $("wisdom-options").hidden = !wisdom;
    const options = [...normal];
    if (wisdom) {
      for (const key of extras) {
        const { shortText, text } = tree.travel.get(key);
        const amount = text.split(" ")[0];
        $(`bonus-${key}`).textContent = `+${amount}`;
        const option = new Option(shortText ?? text, key);
        option.title = text;
        options.push(option);
      }
    }
    field.replaceChildren(...options);
  }

  function render(node, route) {
    const enabled = hasWisdom(tree, editor.plan) && !editor.readOnly;
    if (wisdom !== enabled) updateOptions(enabled);
    $("travel-options").setAttribute("aria-label", editor.readOnly ? "Attributes" : "Travel attribute for new nodes");
    for (const key of keys) {
      const button = $(`travel-${key}`);
      const extra = extras.includes(key);
      button.disabled = !!editor.readOnly || (extra && !wisdom);
      if (button.disabled) {
        button.removeAttribute("aria-pressed");
        button.removeAttribute("title");
      } else {
        button.setAttribute("aria-pressed", String(key === value()));
        const name = extra ? tree.travel.get(key).text : key.toUpperCase();
        button.title = `Use ${name} for new travel nodes`;
      }
    }
    if (!node) return;
    wrapper.hidden = !!editor.readOnly || (route.refund ? !node.isGenericAttribute : !route.attributes || !!route.reason);
    if (wrapper.hidden) return;
    const label = wrapper.querySelector("label");
    if (route.refund) {
      label.textContent = wisdom ? "Effect for this node" : "Attribute for this node";
      field.value = map.nodes[node.key];
    } else {
      label.textContent = wisdom ? "Travel effect" : "Travel attribute";
      field.value = value();
    }
  }

  for (const key of keys) on(`travel-${key}`, "click", () => select(key));
  on("attribute", "change", () => {
    if (editor.readOnly || wrapper.hidden) return;
    if (map.route?.refund && tree.nodes.get(map.selected)?.isGenericAttribute) {
      const nodes = editor.set ? editor.plan.sets[editor.set] : editor.plan.allocated;
      editor.change(replaceAllocations(editor.plan, editor.set, { ...nodes, [map.selected]: field.value }));
    } else if (map.route?.attributes) select(field.value);
  });

  // An unallocated travel socket previews the current Wisdom choice. Saved
  // sockets always show the effect used by this build and weapon set.
  const choice = (node) => map.nodes?.[node.key] ?? (node.isGenericAttribute && wisdom ? value() : undefined);
  return { choice, render, value };
}
