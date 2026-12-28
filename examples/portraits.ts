const portrait = (color: string, shape: string) =>
  `data:image/svg+xml;base64,${Buffer.from(
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 40"><circle cx="20" cy="20" r="20" fill="${color}"/><path d="${shape}" fill="none" stroke="#fff" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/></svg>`,
  ).toString("base64")}`;

export const portraits = {
  coder: portrait("#4f6bed", "M16 14l-6 6 6 6M24 14l6 6-6 6"),
  planner: portrait("#c2622d", "M11 21l6 6 12-13"),
  echo: portrait("#2f8f6b", "M12 24v-8M20 28V12M28 24v-8"),
};
