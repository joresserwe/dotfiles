window.panelHelp = {
  controller(change) {
    let timer;
    function show(next) {
      clearTimeout(timer);
      change(next);
    }
    const close = () => show(null);
    return {
      close,
      trigger(id, named = false) {
        function enter(event) {
          const el = event.currentTarget;
          clearTimeout(timer);
          timer = setTimeout(() => {
            if (el.isConnected) show({ id, el });
          }, named ? 200 : 150);
        }
        return {
          onPointerEnter: enter,
          onPointerLeave: close,
          onFocus(event) { if (event.currentTarget.matches(':focus-visible')) enter(event); },
          onBlur: close,
          onClick(event) { show({ id, el: event.currentTarget }); },
        };
      },
    };
  },
  position(root, card, el, column, fallback) {
    const host = root.getBoundingClientRect();
    const y = node => node.getBoundingClientRect().top - host.top;
    const right = column ? !column.previousElementSibling : el.getBoundingClientRect().left - host.left > host.width / 2;
    const start = column ? Math.max(y(el) - 12, y(column)) : y(fallback(right));
    return {
      top: Math.max(12, Math.min(start, host.height - card.offsetHeight - 12)),
      left: right ? host.width - card.offsetWidth - 12 : 12,
    };
  },
};
