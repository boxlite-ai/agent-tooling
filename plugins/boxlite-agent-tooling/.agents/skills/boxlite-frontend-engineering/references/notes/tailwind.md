# Tailwind CSS notes

Our own summary of the Tailwind CSS v4 docs, which carry no open license; read the originals for detail.

## Class names

- Write every class name in full in the source; the build reads files as text and can't see interpolated names.
- Map a prop to complete class strings through an object, never through string building.
- Put only one utility per CSS property on an element; stylesheet order decides a conflict, not class order.

Sources: [Detecting classes in source files](https://tailwindcss.com/docs/detecting-classes-in-source-files), [Managing style conflicts](https://tailwindcss.com/docs/styling-with-utility-classes#managing-style-conflicts).

## Reuse

- Repeated class lists are fine when one edit can change them all.
- Reuse across files through a component, not a new CSS class.
- Merge conflicting classes from props with a helper such as `tailwind-merge`.

Source: [Managing duplication](https://tailwindcss.com/docs/styling-with-utility-classes#managing-duplication).

## Tokens

- Put a design token in `@theme` only when it should create utilities, such as `--color-brand-500`.
- Put other shared values in `:root` as plain CSS variables.
- Tailwind v4's default palette is OKLCH; contrast is still the author's job.

Source: [Theme variables](https://tailwindcss.com/docs/theme).
