import { Lab } from '@/components/lab/Lab';

// Every tile fetches its own API route, which queries Snowflake at request time
export const dynamic = 'force-dynamic';

export default function Page() {
  return <Lab />;
}
