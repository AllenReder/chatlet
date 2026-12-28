const portrait = (color: string, shape: string) =>
  `data:image/svg+xml;base64,${Buffer.from(
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 40"><circle cx="20" cy="20" r="20" fill="${color}"/><path d="${shape}" fill="none" stroke="#fff" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/></svg>`,
  ).toString("base64")}`;

export const portraits = {
  inbox: portrait("#4f6bed", "M10 14h20v13H10zM10 15l10 7 10-7"),
  travel: portrait("#c2622d", "M10 21l20-9-7 18-4-7z"),
  waves: portrait("#2f8f6b", "M12 24v-8M20 28V12M28 24v-8"),
};
