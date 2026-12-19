export function localDate(milliseconds: number, withTime: boolean = false): string {
  const value = new Date(milliseconds);
  if (!Number.isFinite(value.getTime()) || milliseconds <= 0) return '待核对';
  const day = value.getFullYear() + '年' + (value.getMonth() + 1) + '月' + value.getDate() + '日';
  return withTime ? day + ' ' + String(value.getHours()).padStart(2, '0') + ':' +
    String(value.getMinutes()).padStart(2, '0') : day;
}
