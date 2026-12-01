import { Suspense } from 'react';
import { Lab } from '@/components/lab/Lab';

// Every tile fetches its own API route, which queries Snowflake at request time
export const dynamic = 'force-dynamic';

// Lab keeps its place (tab, issue, page, case) in the URL, read with useSearchParams
export default function Page() {
  return (
    <Suspense>
      <Lab />
    </Suspense>
  );
}
