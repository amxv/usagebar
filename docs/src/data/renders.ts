// Example numbers for the product render. They come from the app's own test
// fixture (Tests/max.json), not from anyone's account.
export type Row = { title: string; left: number; reset: string };
export type PlanRender = {
  name: string;
  headline: [{ title: string; left: number }, { title: string; left: number }];
  rows: Row[];
};

export const plan: PlanRender = {
  name: 'Max',
  headline: [
    { title: 'Weekly', left: 82 },
    { title: 'Weekly Fable', left: 80 }
  ],
  rows: [
    { title: 'Weekly', left: 82, reset: 'Resets in 3d 19h · Sat, 4:00 PM' },
    { title: 'Weekly Fable', left: 80, reset: 'Resets in 3d 19h · Sat, 4:00 PM' }
  ]
};

// Same thresholds as levelColor() in Sources/StatusUI.swift.
export const level = (left: number) => (left < 10 ? 'red' : left < 25 ? 'yellow' : 'green');
