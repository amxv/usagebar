// Example numbers for the product renders. They come from the app's own test
// fixtures (Tests/max.json, Tests/pro.json), not from anyone's account.
export type Row = { title: string; left: number; reset: string };
export type PlanRender = {
  id: 'max' | 'pro';
  name: string;
  headline: [{ label: string; title: string; left: number }, { label: string; title: string; left: number }];
  rows: Row[];
};

export const plans: Record<'max' | 'pro', PlanRender> = {
  max: {
    id: 'max',
    name: 'Max',
    headline: [
      { label: 'W', title: 'Weekly', left: 82 },
      { label: 'F', title: 'Weekly Fable', left: 80 }
    ],
    rows: [
      { title: 'Weekly', left: 82, reset: 'Resets in 3d 19h · Sat, 4:00 PM' },
      { title: 'Weekly Fable', left: 80, reset: 'Resets in 3d 19h · Sat, 4:00 PM' }
    ]
  },
  pro: {
    id: 'pro',
    name: 'Pro',
    headline: [
      { label: '5h', title: '5-hour', left: 63 },
      { label: 'W', title: 'Weekly', left: 39 }
    ],
    rows: [
      { title: '5-hour', left: 63, reset: 'Resets in 2h 52m · 4:00 PM' },
      { title: 'Weekly', left: 39, reset: 'Resets in 3d 19h · Sat, 4:00 PM' }
    ]
  }
};

// Same thresholds as levelColor() in Sources/StatusUI.swift.
export const level = (left: number) => (left < 10 ? 'red' : left < 25 ? 'yellow' : 'green');
