package android.os;

public final class Parcel {
    private final int[] fields;
    private int index;
    public Parcel(int... fields) { this.fields = fields; }
    public int dataAvail() { return Integer.BYTES * (fields.length - index); }
    public int readInt() { return fields[index++]; }
}
